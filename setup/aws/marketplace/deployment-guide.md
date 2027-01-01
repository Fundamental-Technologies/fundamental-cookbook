# Deployment Guide

## Part 1: Deploy Fundamental

### Prerequisites

#### AWS Account

- AWS Account with appropriate permissions
- AWS CLI installed and configured
- Active subscription to the **Fundamental Platform** on [AWS Marketplace](https://aws.amazon.com/marketplace). In the product listing, choose **Continue to Subscribe** and accept the terms before deploying.
- **AutoScaling service-linked role** present in the account. The platform's KMS key grants this role access so EC2 Auto Scaling can encrypt compute-tier EBS volumes. AWS usually creates the role on first Auto Scaling use; in a brand-new account, create it once up front:

  ```bash
  aws iam create-service-linked-role --aws-service-name autoscaling.amazonaws.com
  ```

  If the role already exists, AWS returns `InvalidInput: Service role name ... has been taken`; you can ignore that. Other service-linked roles, including EKS and Elastic Load Balancing, are created by the stack when needed.

#### Consumer VPC

The platform API is private. To call it, provide at least one consumer VPC: the VPC where your client applications run, or where you plan to run a test client. The stack creates an API Gateway VPC endpoint in the subnets you provide.

You must supply:

- **`ConsumerVpc1Id`**: VPC ID for your client application network (for example, `vpc-0abc123def456789a`).
- **`ConsumerVpc1SubnetIds`**: Comma-separated subnet IDs in that VPC (for example, `subnet-111,subnet-222`). These subnets receive the private API endpoint and do not need internet egress.

> **Note:** The consumer subnet does not require a NAT gateway or internet gateway. API traffic stays on the AWS network through the VPC endpoint.

#### TLS Certificate and DNS

The platform is reached over HTTPS on hostnames under a domain you own. The stack does not issue certificates or create hosted zones. Before deploying, have ready:

- **Base domain**: a domain you control, for example `ml.example.com`. The four platform hostnames are created under it (see [Step 3](#3-tls-certificate-and-dns)).
- **ACM certificate** in the deployment region covering those hostnames: a wildcard `*.<BaseDomain>` or a SAN certificate listing all four. A public certificate with DNS validation works even though the endpoints are private. A certificate from AWS Private CA also works if your clients trust that CA.
- **Private Route 53 hosted zone** for the base domain, associated with your consumer VPC. Only needed if you want the stack to create the DNS records for you.

### Networking

#### Platform VPC (created automatically by the stack)

We recommend letting the stack create the platform networking. By default, it creates a dedicated platform VPC with two private subnets across two Availability Zones, route tables, and the required VPC endpoints.

**Bringing an existing VPC (optional):** Set `ExistingVpcId` only when you want the platform resources placed in an existing VPC. You must also supply the six accompanying parameters listed below. The VPC must have:

- Two private subnets in two different Availability Zones (no public IP auto-assignment)
- One route table per subnet, each with a route to a NAT gateway or equivalent egress path
- `EnableDnsHostnames` and `EnableDnsSupport` both enabled on the VPC
- Sufficient CIDR space. The stack's default sizing is a **/16 VPC with two /24 private subnets** (one per AZ). Each private subnet must be **/24 at minimum**; do **not** use /25 or /26 subnets. These IPs are consumed by EKS pod IPs (assigned from the subnets by the VPC CNI), internal load balancers, and VPC endpoint ENIs. Use larger subnets if you expect to scale.

| Parameter | Description |
|-----------|-------------|
| `ExistingVpcId` | ID of the existing VPC (e.g., `vpc-0abc123def456789a`) |
| `ExistingPrivateSubnet1Id` | Private subnet in AZ 1 (e.g., `subnet-0abc123def456789a`) |
| `ExistingPrivateSubnet2Id` | Private subnet in AZ 2 (e.g., `subnet-0def456abc789012b`) |
| `ExistingPrivateRouteTable1Id` | Route table associated with subnet 1 |
| `ExistingPrivateRouteTable2Id` | Route table associated with subnet 2 |
| `ExistingPrivateSubnet1Az` | AZ name for subnet 1 (e.g., `<REGION>a`) |
| `ExistingPrivateSubnet2Az` | AZ name for subnet 2 (e.g., `<REGION>b`) |

For a new account or standard deployment, skip this block and let the stack create the platform VPC.

### Compute Capacity

Ensure your AWS account has capacity for the following instance types in your deployment region:

| Tier | Recommended | Alternative |
|------|-------------|-------------|
| **Model CPU** | `c7i.48xlarge` | `c7i.24xlarge` |
| **Model GPU** | `p5en.48xlarge` | Any type in [Supported GPU instance types](#supported-gpu-instance-types) |
| **ModelOrchestration** | `m7i.12xlarge` (1 instance) | `m7i.4xlarge`, `m7i.8xlarge` |
| **EKS worker nodes** | `m7i.4xlarge` × 4 (two node groups, one per AZ, of 2 nodes each) | `m7i.8xlarge` |
| **EKS additional node** (off by default) | `m7i.4xlarge` × 1 | `m7i.8xlarge`, `r7i.2xlarge`, `r7i.4xlarge` |

#### Supported GPU instance types

The Model GPU tier (`ModelGpuInstanceType`, and `ModelGpuTrainInstanceType` / `ModelGpuPredictInstanceType` for split tiers) is supported on these types:

| Workload | Supported instance types |
|----------|--------------------------|
| **Tabular** (classification and regression) | `g5.8xlarge`, `g5.16xlarge`, `g6.8xlarge`, `g6.16xlarge`, `g6e.4xlarge`, `g6e.8xlarge`, `p4d.24xlarge`, `p5.48xlarge`, `p5en.48xlarge` |
| **Forecasting** | `p5.48xlarge`, `p5en.48xlarge` |

Choose a type from the forecasting row if you use forecasting. Nexus `1.7` is supported only on `p5en.48xlarge`; see [Nexus version](#nexus-version). The template also accepts `g4dn.8xlarge` and `p5e.48xlarge`, but they are not supported. Check that your account has quota for the type in your deployment region before you deploy.

### Container Images

You do **not** host images, supply registry credentials, or run any manual image step. The stack loads the required container images and Helm charts into **your own account's Amazon ECR** before workloads start, so the deployment is self-contained in your account.

**How it works (automatic - this is the default):**

- Fundamental publishes each release, for example `4.0.0`, as one folder in a bundle bucket in your deployment region that your account can read. The folder lists every container image and Helm chart of the release and the versions they run at.
- `ReleaseVersion` selects the release. It is the only version you set: the charts, images and model versions all follow from it.
- The stack's image-importer Lambda runs inside the platform VPC before the Kubernetes workloads, creates the needed ECR repositories in your account, and pushes the release's images there. The helm-deployer Lambda and EKS nodes then pull from your own registry.

Nothing leaves AWS: the bundle download and the image pushes stay inside AWS over VPC endpoints the stack provisions for you (S3 for the bundle, ECR API/Docker for the images). There is no cross-account image pull and no registry credential to manage.

| Parameter | Description | Default |
|-----------|-------------|---------|
| `ReleaseVersion` | The Fundamental release to deploy, for example `4.0.0`. Required. Change it on a stack update to upgrade. | *(none)* |
| `NexusVersion` | The Nexus model version to run, for example `4.0`. Leave empty for the newest version in the release. See [Nexus version](#nexus-version). | *(empty)* |
| `ImageRegistryUri` | ECR prefix the platform pulls from. Leave empty to use your own account's registry (`<account>.dkr.ecr.<region>.amazonaws.com/fundamental`), which the importer populates. | *(empty)* |
| `SkipImageImport` | Leave `false` for the automatic import. Set `true` only if you have loaded the release into your ECR yourself (see the optional pre-scan path below). | `false` |

**Optional - pre-scan the images first.** If your security process requires scanning every image before it reaches your cluster, load the release into your ECR yourself with the included loader, then deploy with `SkipImageImport=true`. The stack then skips the importer and uses the images you already loaded. See the [Image Bundle Guide](./image-bundle-guide.md).

#### Nexus version

A release can run more than one Nexus model version. `NexusVersion` picks one; leave it empty to run the newest version in the release (release `4.0.0` is the exception and runs `3.0`). The stack output `ResolvedNexusVersion` shows the version the deployment runs. If you set a version the release does not include, the deployment fails early with a message that lists the supported versions.

Nexus `1.7` is supported only on `p5en.48xlarge`. The stack does not check this: on a smaller GPU it can start, and then fail on large predictions. If you set `NexusVersion` to `1.7`, keep the GPU type at `p5en.48xlarge`, for both fleets if you use split tiers.

Nexus `4.0` and newer need a GPU with bfloat16 support, which every type in [Supported GPU instance types](#supported-gpu-instance-types) has. The stack refuses `g4dn.8xlarge` unless `NexusVersion` is `1.7` or `3.0`.

### Set Environment Variables

```bash
export AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
export DEPLOYMENT_REGION=us-west-1
export RELEASE_VERSION=4.0.0
```

> **Supported Regions:** `us-west-1`, `us-east-1`, `us-west-2`. Contact Fundamental for another region.

### 1. Permissions: Create the CloudFormation Service Role

Deploy with the provided **CloudFormation Service Role**. CloudFormation assumes this role to create the platform, and the stack grants it EKS cluster-admin so it can bootstrap cluster access entries. This is the supported deployment path.

**How it works:**

- Create the IAM role once.
- Give deployers permission to run CloudFormation and pass that role.
- Pass the same role ARN as the stack's `CloudFormationExecutionRoleArn` parameter and as the deploy command's `--role-arn` (Console: **Permissions**).

**To create the service role:**

1. Download the IAM service role package from:

```
git clone https://github.com/Fundamental-Technologies/fundamental-cookbook.git
```

2. Navigate to the `setup/aws/marketplace/cloudformation-deploy-role` directory:

```bash
cd setup/aws/marketplace/cloudformation-deploy-role
```

3. Run the setup script:

```bash
./create-role.sh
```

4. Note the Role ARN output - you'll use this when deploying.

**What the script creates:**

- IAM Role: `FundamentalPlatform-CFServiceRole`
- Customer-managed policies named `FundamentalPlatform-CFServiceRole-*`, attached to the role.

**User permissions required:**

Users running the deployment need this minimal policy to use the service role:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Action": [
        "cloudformation:CreateStack",
        "cloudformation:UpdateStack",
        "cloudformation:DeleteStack",
        "cloudformation:DescribeStacks",
        "cloudformation:DescribeStackEvents",
        "cloudformation:GetTemplate"
      ],
      "Resource": "*"
    },
    {
      "Effect": "Allow",
      "Action": "iam:PassRole",
      "Resource": "arn:aws:iam::*:role/FundamentalPlatform-CFServiceRole"
    }
  ]
}
```

### 2. Required Information

Collect these values before launching the stack:

| Parameter | Description | Example | Notes |
|-----------|-------------|---------|-------|
| `ReleaseVersion` | The Fundamental release to deploy. | `4.0.0` | Required, with no default. Use the release Fundamental gives you. |
| `AmiId` | Platform AMI for the three EC2 compute tiers | `ami-0abc123def456789a` | Shared with your account by Fundamental (one per region). The Console Launch page pre-fills it; for a CLI deploy, copy it from that page or ask Fundamental. |
| `CloudFormationExecutionRoleArn` | IAM role CloudFormation runs as (also granted EKS cluster-admin to bootstrap access entries) | `arn:aws:iam::123456789012:role/FundamentalPlatform-CFServiceRole` | The service-role ARN from `create-role.sh` (pass the same ARN as `--role-arn`). Keep it **different** from `EksAdminRoleArn`. |
| `ConsumerVpc1Id` | VPC where your applications call the API | `vpc-0abc123def456` | At least one Consumer VPC is required - see [Networking](#networking). |
| `ConsumerVpc1SubnetIds` | Comma-separated subnet IDs in that VPC | `subnet-111,subnet-222` | |
| `CustomCertificateArn` | ACM certificate for the platform hostnames | `arn:aws:acm:us-west-1:123456789012:certificate/abcd1234-...` | Required. Must be in the deployment region - see [Step 3](#3-tls-certificate-and-dns). |
| `BaseDomain` | Domain under which the platform hostnames are created | `ml.example.com` | See [Step 3](#3-tls-certificate-and-dns). |
| `DeploymentName` | Name prefix for resources/buckets (default `fundamental`) | `fundamental` | **Max 19 characters** (it is embedded in S3 bucket names bound by the 63-char limit). |

For every parameter and a ready-to-edit `params.json`, see the [Parameters Reference](./parameters-reference.md).

### 3. TLS Certificate and DNS

The platform exposes four hostnames under your base domain. All of them resolve to one private endpoint, and TLS terminates there using your ACM certificate.

| Hostname | Used by |
|----------|---------|
| `fundamental-api.<BaseDomain>` | Your applications and the SDK |
| `fundamental-portal.<BaseDomain>` | Platform UI |
| `fundamental-keycloak.<BaseDomain>` | Sign-in (OIDC) |
| `fundamental-grafana.<BaseDomain>` | Monitoring dashboards |

The first label, `fundamental`, can be overridden with the advanced parameter `HostPrefix`. Leave it empty, and consult Fundamental before changing it: it changes every hostname, so your certificate and DNS records must cover the new names.

#### A. Request the certificate

In **ACM**, in the deployment region, request a public certificate for `*.<BaseDomain>` (or import one). Validate it with the DNS record ACM gives you, then copy the certificate ARN into `CustomCertificateArn`. Stack creation fails at validation if this parameter is missing.

#### B. Choose how DNS records are created

| Parameter | Description | Default |
|-----------|-------------|---------|
| `CreateRecords` | `true`: the stack creates the four CNAME records. `false`: you create them from the stack outputs after deployment. | `false` |
| `ConsumerVpc1HostedZoneId` | Private hosted zone associated with Consumer VPC 1, where the records are created. One per consumer VPC (`ConsumerVpc2HostedZoneId`, ...). Used when `CreateRecords=true`. | *(empty)* |
| `PlatformHostedZoneId` | Only when your clients run inside the platform VPC itself (existing-VPC deployments). Private hosted zone associated with that VPC. Used when `CreateRecords=true`. | *(empty)* |

**Stack-managed records (recommended):** create a private hosted zone for `<BaseDomain>` in Route 53, associate it with your consumer VPC, and pass its ID as `ConsumerVpc1HostedZoneId` with `CreateRecords=true`.

**Manual records:** leave `CreateRecords=false`. After the stack completes, create a CNAME for each hostname in a private zone your clients resolve. For a consumer VPC, point them at the `ApiEndpointDnsName` output of the `ConsumerVpc1EndpointStack` nested stack. For clients inside the platform VPC, point them at the `PlatformNlbDnsName` root stack output.

### 4. Stack Configuration (Optional)

The defaults are suitable for a standard deployment. Change these only when you need different capacity, versions, or access settings.

#### Compute Tiers

The platform runs three EC2 compute tiers. The API, the portal and the other services run on the EKS worker nodes.

| Tier | Purpose | Default Instance | Default Count |
|------|---------|-----------------|---------------|
| **ModelCPU** | Runs CPU-based model processing and orchestration | `c7i.48xlarge` | 1 |
| **ModelGPU** | Runs GPU-accelerated inference workloads | `p5en.48xlarge` | 1 |
| **ModelOrchestration** | Temporal workflow worker (confidential compute) | `m7i.12xlarge` | 1 |

| Parameter | Description | Default |
|-----------|-------------|---------|
| `ModelCpuInstanceType` | Instance type for CPU model tier | `c7i.48xlarge` |
| `ModelCpuDesiredCapacity` | Number of CPU model instances | `1` |
| `ModelGpuInstanceType` | Instance type for GPU tier. See [Supported GPU instance types](#supported-gpu-instance-types). | `p5en.48xlarge` |
| `ModelGpuDesiredCapacity` | Number of GPU instances | `1` |
| `ModelOrchestrationInstanceType` | Instance type for the Temporal worker tier | `m7i.12xlarge` |
| `ModelOrchestrationDesiredCapacity` | Number of Temporal worker instances. Set `0` to disable this tier. | `1` |

#### Optional: Split Train/Predict Tiers

CPU and GPU workloads can be split into separate **train** and **predict** fleets with independent instance types and sizes. When a split tier is enabled, it replaces the corresponding legacy tier for that workload type. Leave these at `false` for a standard deployment.

| Parameter | Description | Default |
|-----------|-------------|---------|
| `EnableModelCpuTrain` / `EnableModelCpuPredict` | Deploy a dedicated ModelCPU train or predict fleet | `false` |
| `ModelCpuTrainInstanceType` / `ModelCpuPredictInstanceType` | Instance types for each fleet | `c7i.12xlarge` / `c7i.48xlarge` |
| `ModelCpuTrainDesiredCapacity` / `ModelCpuPredictDesiredCapacity` | Fleet sizes | `1` |
| `EnableModelGpuTrain` / `EnableModelGpuPredict` | Deploy a dedicated ModelGPU train or predict fleet | `false` |
| `ModelGpuTrainInstanceType` / `ModelGpuPredictInstanceType` | Instance types for each GPU fleet | `p5en.48xlarge` |
| `ModelGpuTrainDesiredCapacity` / `ModelGpuPredictDesiredCapacity` | Fleet sizes | `1` |

#### Capacity Blocks

For guaranteed GPU capacity, you can use [EC2 Capacity Blocks](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/ec2-capacity-blocks.html). Capacity Blocks are tied to a specific Availability Zone, so the GPU instances must be launched in that AZ.

| Parameter | Description |
|-----------|-------------|
| `PreferredAvailabilityZone` | The AZ where your Capacity Block is reserved (e.g., `us-west-1a`) |
| `CapacityReservationId` | Your Capacity Block reservation ID (e.g., `cr-1234567890abcdef0`) |

> **Note:** When using Capacity Blocks, the GPU instances will only launch in the specified Availability Zone. Ensure your Capacity Block is active and has sufficient capacity for your `ModelGpuDesiredCapacity`.

#### EKS Platform

The stack creates a private EKS cluster for Kubernetes application workloads. Most deployments do not need to change the EKS settings. See the [Parameters Reference](./parameters-reference.md#eks) for the full EKS parameter list, including optional `kubectl` access through `EksAdminRoleArn`.

### 5. Deploy the Platform

Deploy the platform from your AWS Marketplace subscription.

1. Go to **AWS Marketplace** → **Manage subscriptions** → select **Fundamental Platform**
2. Click **Launch CloudFormation stack**
3. Select your preferred **region** and **version**, then click **Continue to Launch**
4. Under **Launch action**, choose **Launch CloudFormation**
5. Click **Launch**

This opens the CloudFormation console with the template pre-filled:

6. Fill in the parameters from Step 2
7. Set the TLS and DNS parameters (see Step 3)
8. Customize compute tiers and capacity blocks as needed (see Step 4)
9. Under **Permissions**, select the `FundamentalPlatform-CFServiceRole` (created in Step 1)
10. Check the box acknowledging IAM resource creation
11. Click **Create stack**

#### Alternative: Deploy via the AWS CLI (`params.json`)

For automation or repeatable deploys, use a `params.json` file instead of the Console form. Copy the **template URL** from the Marketplace **Launch CloudFormation** page, fill in the required values, and run `create-stack`:

```bash
aws cloudformation create-stack \
  --stack-name fundamental \
  --region "$DEPLOYMENT_REGION" \
  --template-url "<MARKETPLACE_TEMPLATE_URL>" \
  --parameters file://params.json \
  --capabilities CAPABILITY_NAMED_IAM CAPABILITY_AUTO_EXPAND \
  --role-arn arn:aws:iam::<ACCOUNT_ID>:role/FundamentalPlatform-CFServiceRole
```

Set `CloudFormationExecutionRoleArn` in `params.json` to the same service-role ARN you pass as `--role-arn`. A minimal `params.json` and the full parameter list are in the [Parameters Reference](./parameters-reference.md).

> **Deployment time:** the stack takes roughly **45 minutes** to reach `CREATE_COMPLETE`. The private EKS cluster, image import, and Helm install run sequentially.

### 6. Verify Deployment

#### A. Verify Root Stack

The root stack should report `CREATE_COMPLETE`.

**Using AWS Console:**

Go to **CloudFormation** → **Stacks** → select your stack → verify the status shows **CREATE_COMPLETE**.

**Using AWS CLI:**

Replace `<your-stack-name>` with your stack name, for example `fundamental`.

```bash
aws cloudformation describe-stacks \
  --stack-name <your-stack-name> \
  --region $DEPLOYMENT_REGION \
  --query 'Stacks[0].StackStatus' \
  --output text
```

#### B. Verify Nested Stacks

Fundamental uses nested stacks. Confirm the nested stacks are healthy.

**Using AWS Console:**

Go to **CloudFormation** → **Stacks** → select your stack → **Resources** tab. All nested stacks (type `AWS::CloudFormation::Stack`) should show **CREATE_COMPLETE**.

**Using AWS CLI:**

Replace `<your-stack-name>` with your stack name, for example `fundamental`.

```bash
aws cloudformation describe-stack-resources \
  --stack-name <your-stack-name> \
  --region $DEPLOYMENT_REGION \
  --query 'StackResources[?ResourceType==`AWS::CloudFormation::Stack`].ResourceStatus' \
  --output text | tr '\t' '\n' | sort | uniq -c
```

#### C. Verify EC2 Instances

You should see the EC2 compute tiers running: `modelcpu`, `modelgpu`, and `model-orchestration` unless you disabled that tier. The private EKS worker nodes also appear as EC2 instances.

**Using AWS Console:**

Go to **EC2** -> **Instances** -> filter by tag `DeploymentName` = your stack name. Verify the expected compute-tier and EKS instances are **Running**.

**Using AWS CLI:**

Replace `<your-stack-name>` with your stack name.

```bash
aws ec2 describe-instances \
  --region $DEPLOYMENT_REGION \
  --filters "Name=tag:DeploymentName,Values=<your-stack-name>" "Name=instance-state-name,Values=running" \
  --query 'length(Reservations[*].Instances[*])' \
  --output text
```

#### D. Note Stack Outputs

**Using AWS Console:**

Go to **CloudFormation** -> **Stacks** -> select your stack -> **Outputs**. Keep these values for application setup.

**Using AWS CLI:**

Replace `<your-stack-name>` with your stack name.

```bash
aws cloudformation describe-stacks \
  --stack-name <your-stack-name> \
  --region $DEPLOYMENT_REGION \
  --query 'Stacks[0].Outputs' \
  --output table
```

### 7. First Login

The platform UI is served at `fundamental-portal.<BaseDomain>`. It resolves only through the private DNS records from Step 3 and is not reachable from the internet.

Get the portal address from the stack outputs:

```bash
aws cloudformation describe-stacks \
  --stack-name <your-stack-name> \
  --region $DEPLOYMENT_REGION \
  --query 'Stacks[0].Outputs[?OutputKey==`PlatformPortalHostName`].OutputValue' \
  --output text
```

From a host in your consumer VPC, open `https://<PlatformPortalHostName>` and sign in as `admin` with the password `admin`. You are asked to set a new password immediately; the initial one is temporary and stops working once you change it.

Use the portal to create API keys and invite the rest of your team.

---

## Part 2: Connect Your Application

Your applications call the platform API at `https://fundamental-api.<BaseDomain>` with an API key, from a network that resolves the private DNS records from Step 3: a consumer VPC, or a network connected to it.

### Stack Outputs Reference

| Output | Use |
|--------|-----|
| `PlatformApiHostName` | API hostname your applications and the SDK call |
| `PlatformPortalHostName` | Portal hostname, where users sign in and create API keys |
| `ConsumerVpc1EndpointId` (to `ConsumerVpc5EndpointId`) | The PrivateLink endpoint the stack created in each consumer VPC |
| `ResolvedNexusVersion` | The Nexus version the deployment runs |

### Create an API key

Sign in to the portal (see [First Login](#7-first-login)) and create an API key. The portal shows a key only once, so store it in your secrets manager. Keys do not expire by default; you can choose an expiry when you create one, and revoke a key at any time.

### Configure the SDK

Install the Python SDK and point it at your deployment. The SDK is not on public PyPI: it installs from Fundamental's Cloudsmith index with a token Fundamental provides for your organization.

```bash
pip install --extra-index-url "https://token:<your-cloudsmith-token>@dl.cloudsmith.io/basic/fundamental/fundamental-client/python/simple/" fundamental-client
export FUNDAMENTAL_API_URL=https://<PlatformApiHostName>
export FUNDAMENTAL_API_KEY=<your-api-key>
```

`FUNDAMENTAL_API_URL` must be the private API hostname of your deployment; without it the SDK calls Fundamental's hosted service.

For a quick test, see [Appendix: Quick Test](#appendix-quick-test).

---

## Troubleshooting

### Stack creation fails with "Access Denied"

- Verify the `FundamentalPlatform-CFServiceRole` was created successfully with `./create-role.sh`, and that you selected it under **Permissions** (Console) or passed it as `--role-arn` (CLI)
- Confirm `CloudFormationExecutionRoleArn` is set to that same role ARN

### Stack creation fails with IAM errors

- Ensure you included `--capabilities CAPABILITY_NAMED_IAM CAPABILITY_AUTO_EXPAND` in the CLI command
- Or checked the IAM acknowledgment boxes in the Console

### Stack creation fails on the release or Nexus version

- `ReleaseVersion` must name a release Fundamental published, for example `4.0.0`. A release that does not exist fails the stack when it reads the release from the bundle bucket, and the stack rolls back.
- If `NexusVersion` is not part of the release, the error lists the versions the release supports. Pick one of them, or leave `NexusVersion` empty.
- A `g4dn.8xlarge` GPU type is refused before any resource is created, unless `NexusVersion` is `1.7` or `3.0`. Choose a GPU type from [Supported GPU instance types](#supported-gpu-instance-types).

### Cannot connect to the API or the portal

- Check that `fundamental-api.<BaseDomain>` resolves from the client to the PrivateLink endpoint. With `CreateRecords=false`, you create the CNAME records from Step 3 yourself.
- Check that the client runs in a consumer VPC you listed at deployment, or in a network routed to it.
- A `401` response means the API key is missing, revoked or expired. Create a new one in the portal.

---

## Delete the deployment

Use [`delete-deployment.sh`](./delete-deployment/): deleting the stack by hand fails while the platform's S3 buckets hold data, and leaves the container images in your ECR. Its README says what is deleted, what stays, and how to keep your trained models.

---

## Appendix: Quick Test

The scripts in [`model-test-access/`](./model-test-access/) launch a small jumpbox in your consumer VPC, install the SDK and open a shell where `nexus-test` runs this test for you. See its README.

To run it yourself instead, use a host that reaches the API, for example a small EC2 instance in your consumer VPC. The host needs Python 3.11 or later, access to `dl.cloudsmith.io` and `pypi.org`, and your Cloudsmith token.

```bash
python3 -m venv nexus-test && . nexus-test/bin/activate
pip install --extra-index-url "https://token:<your-cloudsmith-token>@dl.cloudsmith.io/basic/fundamental/fundamental-client/python/simple/" \
  fundamental-client scikit-learn

export FUNDAMENTAL_API_URL=https://<PlatformApiHostName>
export FUNDAMENTAL_API_KEY=<your-api-key>

cat > test_fundamental.py <<'PY'
from sklearn.datasets import load_breast_cancer
from sklearn.model_selection import train_test_split
from fundamental import NEXUSClassifier

X, y = load_breast_cancer(return_X_y=True)
X_train, X_test, y_train, y_test = train_test_split(X, y, test_size=0.5, random_state=42)

model = NEXUSClassifier()
model.fit(X_train, y_train)
print("Trained model ID:", model.trained_model_id_)
print("Accuracy:", (model.predict(X_test) == y_test).mean())
PY

python test_fundamental.py
```

**Success criteria:** the script prints a `Trained model ID` and an accuracy.
