#!/bin/bash
# ==============================================================================
# Fundamental Platform - Delete a Deployment
# ==============================================================================
#
# USAGE:
#   ./delete-deployment.sh <stack-name> [region] [options]
#
# OPTIONS:
#   --delete-access-logs      also delete the S3 access logs bucket, which is kept
#                             by default
#   --keep-images             keep the container images (the ECR repositories
#                             fundamental/*): a new deployment then starts faster
#   --deployment-name <name>  the DeploymentName of a stack that is already gone, to
#                             remove what it left behind, or of one whose creation never
#                             started (REVIEW_IN_PROGRESS)
#   --yes                     do not ask for confirmation
#   --timeout-minutes <n>     how long to wait for the stack (default 90)
#
# Deletes a Fundamental Platform CloudFormation stack and what CloudFormation cannot
# delete by itself:
#   1. empties the deployment's S3 buckets (every object version): CloudFormation does
#      not delete a bucket that holds anything;
#   2. deletes the stack and waits for it, and removes the unused network interfaces its
#      EKS nodes leave behind: they block the delete of the nodes' security group;
#   3. deletes the EBS volumes the EKS cluster leaves unattached;
#   4. with --delete-access-logs, deletes the access logs bucket;
#   5. deletes the ECR repositories fundamental/* with their images, unless
#      --keep-images is given or another deployment in the region uses them.
#
# This is permanent: trained models, users, API keys and logs are gone. It shows what
# it is about to delete and asks first. It is safe to run again after a failure.
# ==============================================================================

set -euo pipefail

STACK=""
REGION=""
DEPLOYMENT=""
DELETE_ACCESS_LOGS=false
KEEP_IMAGES=false
ASSUME_YES=false
TIMEOUT_MINUTES=90
POLL_SECONDS="${POLL_SECONDS:-30}"

usage() {
  echo "usage: delete-deployment.sh <stack-name> [region] [--delete-access-logs]"
  echo "         [--keep-images] [--deployment-name <name>] [--yes] [--timeout-minutes <n>]"
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

while [ $# -gt 0 ]; do
  case "$1" in
    --delete-access-logs) DELETE_ACCESS_LOGS=true; shift ;;
    --keep-images) KEEP_IMAGES=true; shift ;;
    --yes) ASSUME_YES=true; shift ;;
    --deployment-name) [ $# -ge 2 ] || die "$1 needs a value"; DEPLOYMENT="$2"; shift 2 ;;
    --timeout-minutes) [ $# -ge 2 ] || die "$1 needs a value"; TIMEOUT_MINUTES="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    -*) usage >&2; die "unknown option $1" ;;
    *)
      if [ -z "${STACK}" ]; then STACK="$1"
      elif [ -z "${REGION}" ]; then REGION="$1"
      else usage >&2; die "unexpected argument $1"
      fi
      shift ;;
  esac
done
[ -n "${STACK}" ] || { usage >&2; exit 1; }
REGION="${REGION:-${AWS_REGION:-${AWS_DEFAULT_REGION:-}}}"
[ -n "${REGION}" ] || die "set the region (second argument, or AWS_REGION)"
case "${TIMEOUT_MINUTES}" in ''|*[!0-9]*) die "--timeout-minutes takes a number" ;; esac
command -v aws >/dev/null 2>&1 || die "the AWS CLI v2 is required"

export AWS_PAGER=""
export AWS_REGION="${REGION}" AWS_DEFAULT_REGION="${REGION}"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT
ERR="${WORK}/stderr"

ACCOUNT="$(aws sts get-caller-identity --query Account --output text)" \
  || die "no working AWS credentials"

# --- helpers ------------------------------------------------------------------

# Prints "<stack id> <status>", or nothing when the stack does not exist.
find_stack() {
  if aws cloudformation describe-stacks --stack-name "$1" \
    --query 'Stacks[0].[StackId,StackStatus]' --output text 2>"${ERR}"; then
    return 0
  fi
  grep -q "does not exist" "${ERR}" && return 0
  cat "${ERR}" >&2
  return 1
}

bucket_exists() {
  aws s3api head-bucket --bucket "$1" --expected-bucket-owner "${ACCOUNT}" >/dev/null 2>"${ERR}" && return 0
  grep -qE '\(404\)|Not Found|NoSuchBucket' "${ERR}" && return 1
  die "cannot read s3://$1: $(cat "${ERR}")"
}

# Deletes every object version and delete marker, up to 1000 per request.
empty_bucket() {
  local bucket="$1" batch="${WORK}/batch.json" total=0 count failed
  while :; do
    # shellcheck disable=SC2016  # the backquotes are JMESPath
    aws s3api list-object-versions --bucket "${bucket}" --expected-bucket-owner "${ACCOUNT}" \
      --max-keys 1000 --no-paginate --output json \
      --query '{Objects: [Versions, DeleteMarkers][].{Key: Key, VersionId: VersionId}, Quiet: `true`}' \
      >"${batch}" 2>"${ERR}" || return 1
    count="$(grep -cE '^ *"VersionId": ' "${batch}" || true)"
    [ "${count}" -gt 0 ] || break
    failed="$(aws s3api delete-objects --bucket "${bucket}" --expected-bucket-owner "${ACCOUNT}" \
      --delete "file://${batch}" --query 'Errors[0].[Key,Code,Message]' --output text 2>"${ERR}")" || return 1
    if [ -n "${failed}" ] && [ "${failed}" != "None" ]; then
      echo "object not deleted: ${failed}" >"${ERR}"
      return 1
    fi
    total=$((total + count))
  done
  [ "${total}" -eq 0 ] || echo "   emptied s3://${bucket} (${total} object versions)"
}

# A node that stops while its network plugin releases an interface leaves it behind,
# attached to nothing. Never stops the delete: without the permission it says so once.
INTERFACES_NOTE=false
delete_unused_interfaces() {
  local interface interfaces
  if interfaces="$(aws ec2 describe-network-interfaces --output text --query 'NetworkInterfaces[].NetworkInterfaceId' \
    --filters "Name=tag:cluster.k8s.amazonaws.com/name,Values=${CLUSTER}" "Name=status,Values=available" 2>"${ERR}")"; then
    [ "${interfaces}" != None ] || interfaces=""
    for interface in ${interfaces}; do
      if aws ec2 delete-network-interface --network-interface-id "${interface}" >/dev/null 2>"${ERR}"; then
        echo "   deleted unused network interface ${interface}"
      elif ! grep -q "InvalidNetworkInterfaceID.NotFound" "${ERR}"; then
        interfaces_note
      fi
    done
  else
    interfaces_note
  fi
}

interfaces_note() {
  [ "${INTERFACES_NOTE}" = false ] || return 0
  INTERFACES_NOTE=true
  echo "   could not remove the unused network interfaces of ${CLUSTER}: $(tr '\n' ' ' <"${ERR}")"
}

# The other Fundamental Platform stacks of the region: they pull from the same ECR
# repositories.
other_deployments() {
  aws cloudformation describe-stacks --output text \
    --query "Stacks[?!ParentId && StackId!='${STACK_ID}' && Parameters[?ParameterKey=='DeploymentName']].[StackName]"
}

image_repositories() {
  # shellcheck disable=SC2016  # the backquotes are JMESPath
  aws ecr describe-repositories --output text \
    --query 'repositories[?starts_with(repositoryName, `fundamental/`)].[repositoryName]'
}

print_failures() {
  local nested
  aws cloudformation describe-stack-events --stack-name "$1" --output text \
    --query "StackEvents[?ResourceStatus=='DELETE_FAILED'].[LogicalResourceId,ResourceStatusReason]" || true
  [ "${2:-}" != nested ] || return 0
  for nested in $(aws cloudformation list-stack-resources --stack-name "$1" --output text \
    --query "StackResourceSummaries[?ResourceType=='AWS::CloudFormation::Stack' && ResourceStatus=='DELETE_FAILED'].PhysicalResourceId" || true); do
    print_failures "${nested}" nested
  done
}

# The buckets carry the DeploymentName, not the stack name: a live stack may own them.
no_live_owner() {
  local owner
  owner="$(aws cloudformation describe-stacks --output text \
    --query "Stacks[?!ParentId && Parameters[?ParameterKey=='DeploymentName' && ParameterValue=='${DEPLOYMENT}']].StackName")"
  [ -z "${owner}" ] || [ "${owner}" = None ] \
    || die "deployment ${DEPLOYMENT} belongs to a stack that still exists: ${owner}"
}

# --- what there is to delete --------------------------------------------------

FOUND="$(find_stack "${STACK}")" || die "cannot read stack ${STACK}"
STACK_ID="$(echo "${FOUND}" | awk '{print $1}')"
STATUS="$(echo "${FOUND}" | awk '{print $2}')"

if [ -n "${STACK_ID}" ]; then
  read -r PARENT PROTECTED NAME <<<"$(aws cloudformation describe-stacks --stack-name "${STACK_ID}" --output text \
    --query "Stacks[0].[ParentId || 'none', to_string(EnableTerminationProtection), Parameters[?ParameterKey=='DeploymentName'].ParameterValue | [0]]")"
  [ "${PARENT}" = none ] || die "${STACK} is a nested stack; give the name of the root stack"
  # A stack whose creation never started has no resources and no parameters yet.
  if [ "${STATUS}" = REVIEW_IN_PROGRESS ]; then
    [ -n "${DEPLOYMENT}" ] || die "the creation of ${STACK} never started, so it does not say which deployment it is.
Add --deployment-name <DeploymentName> to delete it."
    no_live_owner
    NAME="${DEPLOYMENT}"
  fi
  [ -n "${NAME}" ] && [ "${NAME}" != None ] \
    || die "${STACK} is not a Fundamental Platform stack (it has no DeploymentName parameter)"
  [ -z "${DEPLOYMENT}" ] || [ "${DEPLOYMENT}" = "${NAME}" ] \
    || die "the DeploymentName of ${STACK} is ${NAME}, not ${DEPLOYMENT}"
  [ "${PROTECTED}" != true ] && [ "${PROTECTED}" != True ] \
    || die "${STACK} has termination protection. Turn it off yourself first if you are sure."
  # CloudFormation refuses to delete a stack in the middle of an update: stop before
  # anything is emptied.
  case "${STATUS}" in
    UPDATE_*IN_PROGRESS) die "${STACK} is ${STATUS}; wait for the update to finish" ;;
  esac
  DEPLOYMENT="${NAME}"
else
  [ -n "${DEPLOYMENT}" ] || die "there is no stack ${STACK} in ${REGION} (account ${ACCOUNT}).
If it is already deleted, add --deployment-name <DeploymentName> to remove what it left behind."
  no_live_owner
fi

# The images are deleted only from the registry the stack fills by default. One the
# customer named in ImageRegistryUri may hold images of their own.
REGISTRY="${ACCOUNT}.dkr.ecr.${REGION}.amazonaws.com/fundamental"
IMAGES_NOTE=""
if [ "${KEEP_IMAGES}" = true ]; then
  IMAGES_NOTE="--keep-images"
elif [ -n "${STACK_ID}" ]; then
  URI="$(aws cloudformation describe-stacks --stack-name "${STACK_ID}" --output text \
    --query "Stacks[0].Parameters[?ParameterKey=='ImageRegistryUri'].ParameterValue | [0]")"
  case "${URI%/}" in
    ''|None|"${REGISTRY}") ;;
    *) IMAGES_NOTE="the stack uses your own registry, ${URI}" ;;
  esac
fi
if [ -z "${IMAGES_NOTE}" ]; then
  OTHERS="$(other_deployments | tr '\n' ' ')"
  [ -z "${OTHERS% }" ] || IMAGES_NOTE="still used by ${OTHERS% }"
fi

CLUSTER="${DEPLOYMENT}-eks"
SUFFIX="${REGION}-${ACCOUNT}"
DATA_BUCKETS="${DEPLOYMENT}-nexus-ephemeral-data-${SUFFIX} ${DEPLOYMENT}-nexus-trained-models-${SUFFIX}"
LOGS_BUCKET="${DEPLOYMENT}-nexus-access-logs-${SUFFIX}"
RERUN="./delete-deployment.sh ${STACK} ${REGION} --deployment-name ${DEPLOYMENT}"
[ "${KEEP_IMAGES}" = false ] || RERUN="${RERUN} --keep-images"
RERUN_WITH_LOGS="${RERUN} --delete-access-logs"
[ "${DELETE_ACCESS_LOGS}" = false ] || RERUN="${RERUN_WITH_LOGS}"

echo "=============================================="
echo "Delete a Fundamental Platform deployment"
echo "  Account:     ${ACCOUNT}"
echo "  Region:      ${REGION}"
echo "  Stack:       ${STACK} (${STATUS:-already deleted})"
echo "  Deployment:  ${DEPLOYMENT}"
echo "=============================================="
echo ""
echo "This permanently deletes:"
[ -z "${STACK_ID}" ] || echo "  - the stack: network, EKS cluster, EC2 instances, load balancers, keys"
for bucket in ${DATA_BUCKETS}; do
  if bucket_exists "${bucket}"; then echo "  - s3://${bucket} and everything in it"; fi
done
echo "  - the EBS volumes of cluster ${CLUSTER}: users, API keys, metrics and logs"
KEEPS=""
if bucket_exists "${LOGS_BUCKET}"; then
  if [ "${DELETE_ACCESS_LOGS}" = true ]; then
    echo "  - s3://${LOGS_BUCKET} and everything in it"
  else
    KEEPS="  - s3://${LOGS_BUCKET} (add --delete-access-logs to delete it)
"
  fi
fi
if [ -n "${IMAGES_NOTE}" ]; then
  KEEPS="${KEEPS}  - the ECR repositories fundamental/* (${IMAGES_NOTE})
"
else
  REPOSITORIES="$(image_repositories)" || die "cannot list the ECR repositories (--keep-images skips them)"
  COUNT="$(printf '%s' "${REPOSITORIES}" | grep -c . || true)"
  echo "  - ${COUNT} ECR repositories fundamental/* and the images in them"
fi
if [ -n "${KEEPS}" ]; then
  echo ""
  echo "It keeps:"
  printf '%s' "${KEEPS}"
fi

if [ "${ASSUME_YES}" = false ]; then
  echo ""
  [ -t 0 ] || die "nobody to confirm; pass --yes to delete without asking"
  read -r -p "Type the stack name (${STACK}) to delete it: " ANSWER
  [ "${ANSWER}" = "${STACK}" ] || die "not confirmed, nothing was deleted"
fi

# 1. Empty the buckets
echo ""
echo "1. Emptying the S3 buckets..."
for bucket in ${DATA_BUCKETS}; do
  if bucket_exists "${bucket}"; then
    empty_bucket "${bucket}" || die "cannot empty s3://${bucket}: $(cat "${ERR}")"
  fi
done
echo "   done"

# 2. Delete the stack, as the service role it was created with
echo ""
echo "2. Deleting the stack (about 40 minutes)..."
if [ -n "${STACK_ID}" ]; then
  aws cloudformation delete-stack --stack-name "${STACK_ID}"
  delete_unused_interfaces
  DEADLINE=$(($(date +%s) + TIMEOUT_MINUTES * 60))
  while :; do
    sleep "${POLL_SECONDS}"
    FOUND="$(find_stack "${STACK_ID}")" \
      || die "lost contact with AWS; the delete goes on without this script. Finish with:
  ${RERUN}"
    STATUS="$(echo "${FOUND}" | awk '{print $2}')"
    case "${STATUS}" in
      ''|DELETE_COMPLETE) break ;;
      DELETE_IN_PROGRESS) ;;
      *)
        echo ""
        echo "The stack is ${STATUS}:"
        print_failures "${STACK_ID}"
        die "the stack was not deleted. Run the same command again: a second try often succeeds.
If it stops on the same resource, send Fundamental the lines above."
        ;;
    esac
    [ "$(date +%s)" -lt "${DEADLINE}" ] \
      || die "still deleting after ${TIMEOUT_MINUTES} minutes; the delete goes on. Finish with:
  ${RERUN}"
    echo "   $(date +%H:%M:%S) ${STATUS}"
    # The platform writes until its instances stop, and a bucket must be empty when
    # CloudFormation gets to it. A bucket deleted in the meantime is no error.
    for bucket in ${DATA_BUCKETS}; do
      if bucket_exists "${bucket}"; then empty_bucket "${bucket}" || true; fi
    done
    delete_unused_interfaces
  done
  echo "   deleted"
else
  echo "   already deleted"
fi

# A delete that went wrong half way can leave a data bucket without its stack.
delete_bucket() {
  local bucket="$1"
  # Access logs arrive hours late: empty again when one lands before the delete.
  for _ in 1 2 3 4 5; do
    empty_bucket "${bucket}" || die "cannot empty s3://${bucket}: $(cat "${ERR}")"
    if aws s3api delete-bucket --bucket "${bucket}" --expected-bucket-owner "${ACCOUNT}" 2>"${ERR}"; then
      echo "   deleted s3://${bucket}"
      return 0
    fi
    grep -q BucketNotEmpty "${ERR}" || break
  done
  die "cannot delete s3://${bucket}: $(cat "${ERR}")"
}

# 3. Delete the volumes the cluster's storage driver leaves behind
echo ""
echo "3. Deleting leftover EBS volumes..."
VOLUMES="$(aws ec2 describe-volumes --output text --query 'Volumes[].VolumeId' \
  --filters "Name=tag:ebs.csi.aws.com/cluster-name,Values=${CLUSTER}" "Name=status,Values=available")"
[ "${VOLUMES}" != None ] || VOLUMES=""
for volume in ${VOLUMES}; do
  aws ec2 delete-volume --volume-id "${volume}"
  echo "   deleted ${volume}"
done
[ -n "${VOLUMES}" ] || echo "   none found"

# 4. Leftover buckets
echo ""
echo "4. Leftover S3 buckets..."
for bucket in ${DATA_BUCKETS}; do
  if bucket_exists "${bucket}"; then delete_bucket "${bucket}"; fi
done
if ! bucket_exists "${LOGS_BUCKET}"; then
  echo "   none"
elif [ "${DELETE_ACCESS_LOGS}" = true ]; then
  delete_bucket "${LOGS_BUCKET}"
else
  echo "   kept s3://${LOGS_BUCKET}"
  echo "   A new deployment named ${DEPLOYMENT} in ${REGION} needs it gone. To delete it later:"
  echo "   ${RERUN_WITH_LOGS}"
fi

# 5. The container images
echo ""
echo "5. ECR repositories..."
if [ -z "${IMAGES_NOTE}" ]; then
  # A deployment may have been created since the start.
  OTHERS="$(other_deployments | tr '\n' ' ')"
  [ -z "${OTHERS% }" ] || IMAGES_NOTE="still used by ${OTHERS% }"
fi
if [ -n "${IMAGES_NOTE}" ]; then
  echo "   kept fundamental/* (${IMAGES_NOTE})"
else
  COUNT=0
  for repository in $(image_repositories); do
    aws ecr delete-repository --repository-name "${repository}" --force >/dev/null 2>"${ERR}" \
      || die "cannot delete ECR repository ${repository}: $(cat "${ERR}")
Finish with:
  ${RERUN}"
    COUNT=$((COUNT + 1))
  done
  echo "   deleted ${COUNT} repositories"
fi

echo ""
echo "=============================================="
echo "Deployment ${DEPLOYMENT} deleted."
echo "=============================================="
