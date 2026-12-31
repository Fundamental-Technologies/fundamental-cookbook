# Delete a Deployment

Deleting the CloudFormation stack alone does not remove a Fundamental Platform deployment: the delete fails while the platform's S3 buckets hold data, and it leaves the access logs bucket, the storage volumes of the EKS cluster and the container images in ECR behind. `delete-deployment.sh` takes care of all of it.

> **This is permanent.** Trained models, users, API keys, metrics and logs are deleted and cannot be recovered. Your consumer VPC, your TLS certificate and your hosted zone are not touched.

## Before you start

- **Trained models you want to keep:** copy them out first. Their encryption key goes with the stack, so an object left encrypted with it cannot be read afterwards.

  ```bash
  aws s3 sync s3://<DeploymentName>-nexus-trained-models-<region>-<account-id> s3://<your-bucket>/fundamental-models
  ```

- **Keep the deploy role** (`FundamentalPlatform-CFServiceRole`) until the stack is gone: CloudFormation deletes the stack with the role it was created with.
- **Stop anything you added yourself** in the platform VPC, for example the [cluster debug relay](../cluster-debug-access/) (`stop-debug-access.sh`) or the [test jumpbox](../model-test-access/) (`stop-model-test.sh`). A resource left in the VPC blocks its deletion.

## Prerequisites

- **AWS CLI v2** configured for the account where the platform is deployed (for example with `AWS_PROFILE`), and `bash`.
- An IAM identity with the permissions [below](#permissions).
- About 40 minutes. Keep the terminal open, with credentials that last that long. If they expire, the stack keeps deleting and the script prints the command that finishes the job.

## Usage

```bash
AWS_PROFILE=<your-profile> ./delete-deployment.sh <stack-name> <region>
```

The script shows the account, the stack and what it is about to delete, and starts only after you type the stack name. Then it:

1. empties the platform's data buckets, every object version included;
2. deletes the stack and waits for it, and removes the unused network interfaces the EKS nodes can leave behind, which block the delete;
3. deletes the EBS volumes the EKS cluster leaves unattached;
4. reports the access logs bucket it kept, or deletes it if you asked for that;
5. deletes the `fundamental/*` ECR repositories with the container images in them.

| Option | Purpose |
|--------|---------|
| `--delete-access-logs` | Also delete the S3 access logs bucket. By default it is kept, so you still have the record of who read the platform's buckets. Its logs expire after 90 days. |
| `--keep-images` | Keep the `fundamental/*` ECR repositories. Use it when you will deploy again in this region: images that are already there are not loaded again, so the new deployment is ready sooner. |
| `--deployment-name <name>` | The `DeploymentName` of a stack that is already deleted, to remove what it left behind, or of a stack in `REVIEW_IN_PROGRESS`, whose creation never started. |
| `--yes` | Do not ask for confirmation. |
| `--timeout-minutes <n>` | How long to wait for the stack. Default 90. |

Every deployment in the same account and region pulls from the same ECR repositories. The script keeps them by itself while another Fundamental Platform stack exists there, and when the stack uses a registry of your own (`ImageRegistryUri`). It deletes every repository whose name starts with `fundamental/`: if you put images of your own under that prefix, move them first or pass `--keep-images`.

To deploy again with the same `DeploymentName` in the same region, delete the access logs bucket too: the new stack creates a bucket of that name.

## What stays

| Resource | Why |
|----------|-----|
| Access logs bucket `<DeploymentName>-nexus-access-logs-<region>-<account-id>` | Kept unless you pass `--delete-access-logs` |
| ECR repositories `fundamental/*` | Kept only with `--keep-images`, or while another deployment in the region uses them |
| KMS keys | AWS deletes them 30 days after the stack. Until then you can cancel the deletion in the KMS console. |
| The deploy role | Delete it with [`delete-role.sh`](../cloudformation-deploy-role/) when no deployment uses it |

## If the delete fails

The script prints the resources CloudFormation could not delete, and why. Run the same command again: a second try often succeeds, because the first one released what was in the way. If it stops on the same resource again, check that you left nothing of your own in the platform VPC, then send Fundamental the lines the script printed.

A stack with termination protection is refused. Turn the protection off yourself if you are sure:

```bash
aws cloudformation update-termination-protection --no-enable-termination-protection \
  --stack-name <stack-name> --region <region>
```

## Permissions

CloudFormation deletes the stack's resources with the deploy role. The script itself needs:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "cloudformation:DeleteStack",
        "cloudformation:DescribeStacks",
        "cloudformation:ListStacks",
        "cloudformation:DescribeStackEvents",
        "cloudformation:ListStackResources",
        "ec2:DescribeVolumes",
        "ec2:DescribeNetworkInterfaces",
        "ecr:DescribeRepositories"
      ],
      "Resource": "*"
    },
    {
      "Effect": "Allow",
      "Action": [
        "s3:ListBucket",
        "s3:ListBucketVersions",
        "s3:DeleteObject",
        "s3:DeleteObjectVersion",
        "s3:DeleteBucket"
      ],
      "Resource": [
        "arn:aws:s3:::<DeploymentName>-nexus-*",
        "arn:aws:s3:::<DeploymentName>-nexus-*/*"
      ]
    },
    {
      "Effect": "Allow",
      "Action": "ecr:DeleteRepository",
      "Resource": "arn:aws:ecr:<region>:<account-id>:repository/fundamental/*"
    },
    {
      "Effect": "Allow",
      "Action": "ec2:DeleteVolume",
      "Resource": "*",
      "Condition": {
        "StringEquals": { "aws:ResourceTag/ebs.csi.aws.com/cluster-name": "<DeploymentName>-eks" }
      }
    },
    {
      "Effect": "Allow",
      "Action": "ec2:DeleteNetworkInterface",
      "Resource": "*",
      "Condition": {
        "StringEquals": { "aws:ResourceTag/cluster.k8s.amazonaws.com/name": "<DeploymentName>-eks" }
      }
    }
  ]
}
```

With `--keep-images` the two `ecr` permissions are not needed.
