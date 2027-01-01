# Parameters Reference

This is the complete CloudFormation parameter reference for Fundamental Platform 4.x, including a ready-to-edit `params.json` for AWS CLI deploys. Most parameters have production-ready defaults; a standard deployment only requires the values in the **Required** group below.

> The Marketplace Console launch shows the same parameters as a form and pre-fills version-pinned values. Use this reference for CLI deploys or before changing a non-default parameter.

---

## Required Parameters

| Parameter | What it is | How to get the value |
|-----------|-----------|----------------------|
| `ReleaseVersion` | The Fundamental release to deploy, for example `4.0.0`. | Fundamental gives you the release. Change it on a stack update to upgrade (see the [Upgrade Guide](./update-guide.md)). |
| `AmiId` | Platform AMI for the EC2 compute tiers. | Fundamental shares this AMI with your account, one per region. The Console Launch page pre-fills it; for CLI deploys, copy it from that page or ask Fundamental for the AMI ID in your region. |
| `CloudFormationExecutionRoleArn` | IAM role CloudFormation runs as. The stack grants this role EKS cluster-admin to bootstrap cluster access entries. | The `FundamentalPlatform-CFServiceRole` ARN from `create-role.sh`. Pass the same ARN as `--role-arn` (Console: **Permissions**). |
| `ConsumerVpc1Id` | The VPC where your client applications run and call the private API from. **At least one Consumer VPC is required.** | An existing VPC in your account, or create a minimal one (see the Deployment Guide → Networking). |
| `ConsumerVpc1SubnetIds` | Comma-separated subnet IDs in that VPC that receive the API endpoint. | Subnets in `ConsumerVpc1Id`. No internet egress required. |
| `CustomCertificateArn` | ACM certificate for the four platform hostnames, in the deployment region. | See the Deployment Guide → TLS Certificate and DNS. |
| `BaseDomain` | Domain under which the platform hostnames are created, for example `ml.example.com`. | A domain you control. |

> **`CloudFormationExecutionRoleArn` vs `EksAdminRoleArn`:** keep them as different roles. `CloudFormationExecutionRoleArn` is the deploy role. `EksAdminRoleArn` is an optional human or SSO role for `kubectl`. Reusing the same ARN makes the stack try to create a duplicate EKS access entry and fail.

---

## Strongly Recommended

| Parameter | Default | Notes |
|-----------|---------|-------|
| `DeploymentName` | `fundamental` | Prefixes resource and S3 bucket names. **Max 19 characters** because it is embedded in bucket names like `<name>-nexus-trained-models-<region>-<account>`. |
| `EksAdminRoleArn` | *(empty)* | Optional IAM role granted `kubectl` cluster-admin through an EKS access entry. Leave empty if you do not need direct cluster access. Access must originate inside the platform VPC. |

---

## Networking

| Parameter | Default | Notes |
|-----------|---------|-------|
| `ExistingVpcId` | *(empty)* | Leave empty to let the stack create the platform VPC. Set to deploy into a VPC you control (then the six `ExistingPrivate*` params below are required). |
| `ExistingPrivateSubnet1Id` / `ExistingPrivateSubnet2Id` | *(empty)* | Two private subnets in two AZs. Required when `ExistingVpcId` is set. |
| `ExistingPrivateRouteTable1Id` / `ExistingPrivateRouteTable2Id` | *(empty)* | One route table per subnet. |
| `ExistingPrivateSubnet1Az` / `ExistingPrivateSubnet2Az` | *(empty)* | AZ names, e.g. `us-west-1a`, `us-west-1b`. |
| `VpcCidr` | `10.0.0.0/16` | Platform VPC CIDR (must match when bringing an existing VPC). |
| `PrivateSubnet1Cidr` / `PrivateSubnet2Cidr` | `10.0.11.0/24` / `10.0.12.0/24` | Used only when creating a new VPC. |
| `ConsumerVpc2Id` through `ConsumerVpc5Id` plus subnet IDs | *(empty)* | Up to four additional consumer VPCs. |
| `ConsumerVpc1HostedZoneId` through `ConsumerVpc5HostedZoneId` | *(empty)* | Private hosted zone of each consumer VPC, where the stack creates the host records when `CreateRecords=true`. |
| `CreateVpcEndpoints` | `true` | Master toggle for all VPC endpoints. Set `false` only if you have already provisioned them in your VPC. |
| `CreateEndpoint*` (S3, Kms, Monitoring, Logs, Ssm, SsmMessages, Ec2Messages, SecretsManager, Sts, MeteringMarketplace) | `true` | Per‑service endpoint toggles. Leave on unless an endpoint already exists. |

---

## Compute Tiers (EC2)

| Parameter | Default | Notes |
|-----------|---------|-------|
| `ModelCpuInstanceType` | `c7i.48xlarge` | CPU model tier. Allowed: `c7i.48xlarge`, `c7i.24xlarge`, `c7i.12xlarge`, `m5.8xlarge`. |
| `ModelCpuDesiredCapacity` | `1` | |
| `ModelGpuInstanceType` | `p5en.48xlarge` | GPU tier. Supported for tabular: `g5.8xlarge`, `g5.16xlarge`, `g6.8xlarge`, `g6.16xlarge`, `g6e.4xlarge`, `g6e.8xlarge`, `p4d.24xlarge`, `p5.48xlarge`, `p5en.48xlarge`. Supported for forecasting: `p5.48xlarge`, `p5en.48xlarge`. Nexus `1.7` is supported only on `p5en.48xlarge`. See [Supported GPU instance types](./deployment-guide.md#supported-gpu-instance-types). |
| `ModelGpuDesiredCapacity` | `1` | |
| `ModelOrchestrationInstanceType` | `m7i.12xlarge` | Temporal workflow worker (confidential compute). Allowed: `m7i.4xlarge`, `m7i.8xlarge`, `m7i.12xlarge`, `m5.8xlarge`. |
| `ModelOrchestrationDesiredCapacity` | `1` | Set `0` to disable the Temporal worker tier entirely. |
| `PreferredAvailabilityZone` | *(empty)* | AZ for GPU Capacity Block (e.g. `us-west-1a`). |
| `CapacityReservationId` | *(empty)* | GPU Capacity Block reservation (e.g. `cr-1234567890abcdef0`). |
| `ModelCpuS3Path` / `ModelGpuS3Path` / `ModelOrchestrationS3Path` | *(empty)* | Advanced: per-tier override of the model artifacts. Leave empty; the release and `NexusVersion` select them. Set only when Fundamental gives you a value. |

### Optional: Split Train/Predict Tiers

For advanced deployments only. Leave all of these at `false` for a standard deployment.

| Parameter | Default | Notes |
|-----------|---------|-------|
| `EnableModelCpuTrain` / `EnableModelCpuPredict` | `false` | Dedicated CPU fleet for training or inference. When enabled, replaces the legacy ModelCPU tier for that workload type. |
| `ModelCpuTrainInstanceType` / `ModelCpuPredictInstanceType` | `c7i.12xlarge` / `c7i.48xlarge` | |
| `ModelCpuTrainDesiredCapacity` / `ModelCpuPredictDesiredCapacity` | `1` | |
| `EnableModelGpuTrain` / `EnableModelGpuPredict` | `false` | Dedicated GPU fleet for training or inference. |
| `ModelGpuTrainInstanceType` / `ModelGpuPredictInstanceType` | `p5en.48xlarge` | Same supported types as `ModelGpuInstanceType`. |
| `ModelGpuTrainDesiredCapacity` / `ModelGpuPredictDesiredCapacity` | `1` | |

---

## EKS

| Parameter | Default | Notes |
|-----------|---------|-------|
| `EksNodeInstanceType` | `m7i.4xlarge` | Worker node type (two general‑purpose node groups, one per AZ). Allowed: `m7i.4xlarge`, `m7i.8xlarge`. |
| `EksNodeDesiredCapacity` | `2` | Nodes per AZ group. |
| `EksNodeMinCapacity` / `EksNodeMaxCapacity` | `1` / `2` | Auto Scaling bounds per group. |
| `EksNodeRootVolumeSize` | `100` | Root EBS GiB per node. |
| `EnableEksHeavyNodeGroup` | `false` | Runs one additional dedicated (tainted) EKS node for heavier workloads, on top of the worker nodes. Disabled by default; set `true` only if Fundamental tells you a workload needs the extra reserved capacity. |
| `EksHeavyNodeInstanceType` | `m7i.4xlarge` | Instance type for the additional node. Allowed: `m7i.4xlarge`, `m7i.8xlarge`, `r7i.2xlarge`, `r7i.4xlarge`. |
| `EksHeavyNodeDesiredCapacity` / `EksHeavyNodeMinCapacity` / `EksHeavyNodeMaxCapacity` | `1` / `1` / `1` | Auto Scaling bounds for the additional node. |
| `PrivateEksClusterEndpoint` | `true` | Private‑only API endpoint. |
| `EksServiceIpv4Cidr` | `172.21.0.0/16` | Kubernetes service CIDR. |
| `EksNodeAmiId` | *(empty)* | Optional override; empty uses the EKS‑optimized AMI. |
| `EnableCloudWatchObservabilityAddon` | `false` | Turns on AWS Container Insights for the cluster. The platform includes its own dashboards. |
| `HelmOperationTimeoutSeconds` | `850` | Timeout for each Helm install or upgrade. Leave the default. |

---

## Release and Images

`ReleaseVersion` selects the release. It pins every chart, container image and model version the deployment runs, so it is the only version you set. Fundamental gives you the release; change it on a stack update to upgrade.

| Parameter | Default | Notes |
|-----------|---------|-------|
| `ReleaseVersion` | *(none, required)* | The release to deploy, for example `4.0.0`. The stack reads the release from the bundle bucket in your deployment region. |
| `NexusVersion` | *(empty)* | The Nexus model version to run, for example `4.0`. Empty runs the newest version in the release (release `4.0.0` runs `3.0`); the `ResolvedNexusVersion` output shows the version in use. A version the release does not include fails the deployment early with the list of supported versions. Nexus `4.0` and newer do not run on `g4dn.8xlarge`; every supported GPU type works. Nexus `1.7` is supported only on `p5en.48xlarge`. |
| `ImageRegistryUri` | *(empty)* | Empty means the importer loads images into **your own** ECR (`<account>.dkr.ecr.<region>.amazonaws.com/fundamental`) and the platform pulls from there. |
| `SkipImageImport` | `false` | Leave `false` for automatic import. Set `true` only if you loaded the release into your ECR yourself first; see the [Image Bundle Guide](./image-bundle-guide.md). |

> The Kubernetes control-plane version is fixed by the template (currently **1.36**) and is not customer-settable.

---

## TLS and DNS

| Parameter | Default | Notes |
|-----------|---------|-------|
| `CustomCertificateArn` | *(none, required)* | ACM certificate in the deployment region covering `*.<BaseDomain>`, or the four hostnames. |
| `BaseDomain` | *(empty)* | Domain for the four hostnames `fundamental-api`, `fundamental-portal`, `fundamental-keycloak` and `fundamental-grafana`. |
| `CreateRecords` | `false` | `true`: the stack creates the four CNAME records in each consumer VPC's hosted zone (or in `PlatformHostedZoneId`). `false`: you create them from the stack outputs. |
| `PlatformHostedZoneId` | *(empty)* | Only for clients inside the platform VPC itself (existing-VPC deployments): private hosted zone associated with that VPC. |

---

## Unused

`ApiInstanceType` and `ApiDesiredCapacity` are still in the template so that updates of older stacks keep working, but they have no effect: the API runs on the EKS worker nodes. Leave them at their defaults.

---

## Logging (optional)

| Parameter | Default | Notes |
|-----------|---------|-------|
| `OtelLogRetentionDays` | `7` | Retention in days of the platform pod-log group in CloudWatch. |
| `EnableVendorLogForwarding` | `false` | Opt-in: forward platform pod logs to Fundamental support. When `false`, all logs stay in your account. |
| `VendorLogForwardingDestinationArn` | *(empty)* | Leave empty to use the standard Fundamental destination for your region. |
| `RsyslogHost` | *(empty)* | Remote syslog server; empty disables forwarding. |
| `RsyslogPort` / `RsyslogProtocol` | `514` / `tcp` | |
| `RsyslogCollectFiles` | *(empty)* | Comma‑separated globs to forward. |
| `RsyslogFilter` | `auth.info;authpriv.info;*.crit` | Facility/severity filter. |

---

## Advanced

Leave these at their defaults. Please consult Fundamental before changing any of them.

| Parameter | Default | Notes |
|-----------|---------|-------|
| `HostPrefix` | *(empty)* | Replaces the first label, `fundamental`, of the four hostnames. Changing it on a running stack changes every hostname, so the certificate and DNS records must cover the new names. |
| `RedeployNonce` | *(empty)* | Any new value re-runs the release install on a stack update even when `ReleaseVersion` is unchanged. Used only when Fundamental asks you to. |
| `BundleS3Bucket` | *(empty)* | Override for the bucket holding the release. Empty uses Fundamental's bundle bucket in your deployment region. |
| `ModelImagesS3Bucket` | *(empty)* | Override for the bucket holding the encrypted model images. Empty uses Fundamental's bucket in your deployment region. |
| `ExistingHelmDeployerLambdaRoleArn` | *(empty)* | An existing role for the Helm deployer Lambda. Empty lets the stack create it. |

---

## `params.json` template (CLI deploy)

Fill the required values: `ReleaseVersion`, `AmiId`, `CloudFormationExecutionRoleArn`, `ConsumerVpc1Id`, `ConsumerVpc1SubnetIds`, `CustomCertificateArn` and `BaseDomain`. Everything else uses the template default. `DeploymentName` defaults to `fundamental`; `EksAdminRoleArn` is optional.

Do not change `ModelGpuInstanceType` as a capacity workaround without checking with Fundamental.

```json
[
  { "ParameterKey": "ReleaseVersion",                 "ParameterValue": "4.0.0" },
  { "ParameterKey": "DeploymentName",                 "ParameterValue": "fundamental" },
  { "ParameterKey": "AmiId",                          "ParameterValue": "ami-REPLACE_ME" },
  { "ParameterKey": "CloudFormationExecutionRoleArn", "ParameterValue": "arn:aws:iam::<ACCOUNT_ID>:role/FundamentalPlatform-CFServiceRole" },
  { "ParameterKey": "ConsumerVpc1Id",                 "ParameterValue": "vpc-REPLACE_ME" },
  { "ParameterKey": "ConsumerVpc1SubnetIds",          "ParameterValue": "subnet-REPLACE_ME,subnet-REPLACE_ME_2" },
  { "ParameterKey": "CustomCertificateArn",           "ParameterValue": "arn:aws:acm:<REGION>:<ACCOUNT_ID>:certificate/REPLACE_ME" },
  { "ParameterKey": "BaseDomain",                     "ParameterValue": "ml.example.com" },
  { "ParameterKey": "CreateRecords",                  "ParameterValue": "true" },
  { "ParameterKey": "ConsumerVpc1HostedZoneId",       "ParameterValue": "Z_REPLACE_ME" },
  { "ParameterKey": "EksAdminRoleArn",                "ParameterValue": "arn:aws:iam::<ACCOUNT_ID>:role/<your-kubectl-role>" }
]
```

> With `CreateRecords=false`, drop `ConsumerVpc1HostedZoneId` and create the DNS records yourself after deployment. To pick a Nexus version, customize EKS or enable split tiers, add the relevant rows from the tables above.

### Deploy command

Get the **template URL** from the Marketplace **Launch CloudFormation** page, then:

```bash
aws cloudformation create-stack \
  --stack-name fundamental \
  --region "$DEPLOYMENT_REGION" \
  --template-url "<MARKETPLACE_TEMPLATE_URL>" \
  --parameters file://params.json \
  --capabilities CAPABILITY_NAMED_IAM CAPABILITY_AUTO_EXPAND \
  --role-arn arn:aws:iam::<ACCOUNT_ID>:role/FundamentalPlatform-CFServiceRole
```

Pass the `FundamentalPlatform-CFServiceRole` ARN as `--role-arn` and set `CloudFormationExecutionRoleArn` in `params.json` to the same ARN.

Track progress with:

```bash
aws cloudformation describe-stack-events --stack-name fundamental --region "$DEPLOYMENT_REGION" \
  --query 'StackEvents[?contains(ResourceStatus, `FAILED`)].[LogicalResourceId,ResourceStatusReason]' --output table
```

The deployment takes roughly **45 minutes** because EKS, image import, and Helm install run sequentially. See the [Deployment Guide](./deployment-guide.md) for verification and application setup.
