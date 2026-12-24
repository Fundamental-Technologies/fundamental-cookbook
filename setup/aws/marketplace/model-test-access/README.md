# Model Test Jumpbox

The Fundamental Platform API is private. It is reached at `https://<PlatformApiHostName>` (for example `fundamental-api.<BaseDomain>`) only from a **consumer VPC**, through the AWS PrivateLink endpoint the deployment created there, and every call needs an **API key** created in the portal.

That means you cannot call the model from your laptop directly. These scripts test the same path your application uses by running from a small jumpbox inside a consumer VPC:

| Script | What it does |
|--------|--------------|
| `start-model-test.sh` | Launches a tiny jumpbox EC2 instance in a **consumer VPC**, installs the Fundamental SDK, and drops you into a shell - over **SSM** (default) or **SSH** - with `FUNDAMENTAL_API_URL` already set. |
| `stop-model-test.sh`  | Deletes the jumpbox and every resource the start script created. |

Two connection modes are supported (set with `ACCESS_MODE`):

- **`ssm`** (default) - connect over AWS Systems Manager. No public IP and no SSH key; needs the Session Manager plugin locally and SSM connectivity in the consumer VPC.
- **`ssh`** - connect over SSH with a key pair. The jumpbox gets a public IP in a public subnet, with port 22 locked to your IP. Use this when you do not have SSM.

## How it works

```
your laptop                consumer VPC                          platform VPC
+-----------+   SSM shell   +-------------+   HTTPS + API key    +------------------+
|  aws ssm  |-------------->|  jumpbox EC2|--------------------->|  internal NLB    |
|  start-   |  (Systems Mgr)|  + SDK      |  PrivateLink         |  -> API on EKS   |
|  session  |               |             |  endpoint            |                  |
+-----------+               +-------------+                      +------------------+
```

- The jumpbox runs **inside a consumer VPC** that has the deployment's API endpoint. It never runs in the Fundamental platform VPC.
- The script finds that VPC from the stack outputs `ConsumerVpc1EndpointId` to `ConsumerVpc5EndpointId`, and the API hostname from `PlatformApiHostName`.
- If the API hostname does not resolve in that VPC (you chose `CreateRecords=false` and have not created the records yet), the jumpbox maps it to the endpoint's private IP in `/etc/hosts`, so the test still runs.
- You run the Python test **on the jumpbox** and enter your API key there. The script never sends the API key anywhere; it passes only the Cloudsmith token to the jumpbox, to install the SDK.

## Prerequisites

- **AWS CLI v2** configured for the account and region where the platform is deployed (e.g. via `AWS_PROFILE`).
- For **SSM mode** (default): the **Session Manager plugin** for the AWS CLI: <https://docs.aws.amazon.com/systems-manager/latest/userguide/session-manager-working-with-install-plugin.html>
- For **SSH mode** (`ACCESS_MODE=ssh`): an SSH client. The script creates a key pair, opens port 22 to your current public IP, and launches the jumpbox in a **public subnet** of the consumer VPC.
- **A consumer VPC.** At least one consumer VPC must be configured on the deployment through `ConsumerVpc1Id` / `ConsumerVpc1SubnetIds` or one of the additional `ConsumerVpc<N>*` parameter groups.
- **The jumpbox needs egress** to `dl.cloudsmith.io` (for `fundamental-client`) and `pypi.org` (for `numpy` / `scikit-learn`). In **SSM mode** it also needs SSM connectivity (`ssm` / `ssmmessages` / `ec2messages` interface endpoints, or a NAT path); in **SSH mode** the public subnet's internet gateway covers both.
- The deployment and the consumer VPC must be in the **same AWS account**.
- **A Cloudsmith token** for the `fundamental-client` index. The SDK is not on public PyPI; Fundamental provides the token for your organization. Export it as `CLOUDSMITH_API_KEY`, or the script asks for it (input hidden).
- **An API key.** Sign in to the portal at `https://<PlatformPortalHostName>` and create one. See the [Deployment Guide](../deployment-guide.md#part-2-connect-your-application).
- Permissions to create an EC2 instance, a security group, and an IAM role/instance profile in the account.

## Usage

From this directory:

```bash
# Start: provisions the jumpbox, installs the SDK, and opens a shell (SSM by default).
CLOUDSMITH_API_KEY=<token> AWS_PROFILE=<your-profile> ./start-model-test.sh <stack-name> <region>
```

To connect over SSH instead (no Session Manager plugin required):

```bash
CLOUDSMITH_API_KEY=<token> AWS_PROFILE=<your-profile> ACCESS_MODE=ssh \
  ./start-model-test.sh <stack-name> <region>
```

Once you are in the shell, run the prebuilt NEXUS smoke test. It asks for your API key (input hidden):

```bash
nexus-test
```

It trains and predicts a small classifier and prints:

```
trained_model_id: <id>
accuracy: <float>
```

To iterate on your own test:

```bash
export FUNDAMENTAL_API_KEY=<your-api-key>
source /opt/fundamental/venv/bin/activate
vi /opt/fundamental/nexus_test.py
python /opt/fundamental/nexus_test.py
```

When you are done, `exit` the shell, then tear everything down:

```bash
AWS_PROFILE=<your-profile> ./stop-model-test.sh <stack-name> <region>
```

The stack name is the name of the CloudFormation stack you deployed, for example `fundamental`.

### Options (environment variables)

| Variable | Default | Purpose |
|----------|---------|---------|
| `CONSUMER_VPCE_ID` | auto-discovered | Pin the jumpbox to a specific consumer API endpoint. By default the script uses the first of `ConsumerVpc1EndpointId` to `ConsumerVpc5EndpointId`. |
| `CLOUDSMITH_API_KEY` | asked for | Cloudsmith token used to install `fundamental-client` from `dl.cloudsmith.io`. Fundamental provides it. |
| `SDK_VERSION` | latest | `fundamental-client` version to install, e.g. `SDK_VERSION=x.y.z`. |
| `ACCESS_MODE` | `ssm` | `ssm` connects over Systems Manager (no public IP / SSH key); `ssh` launches in a public subnet with a key pair and connects over SSH. |
| `KEY_NAME` | `fundamental-model-test-key` | (SSH mode) EC2 key pair name; created if missing. |
| `KEY_FILE` | `./<KEY_NAME>.pem` | (SSH mode) Local path to the private key, written when the key pair is created. |
| `SSH_CIDR` | your detected IP `/32` | (SSH mode) CIDR allowed inbound on port 22. |
| `SSH_SUBNET_ID` | auto-discovered public subnet | (SSH mode) Public subnet to launch the jumpbox in. |
| `INSTANCE_TYPE` | `t4g.small` | Jumpbox instance type. The script auto-selects the matching Amazon Linux 2023 AMI architecture. |

Region may be passed as the second argument or via `AWS_REGION` / `AWS_DEFAULT_REGION`.

## Notes and troubleshooting

- **Re-running `start` is safe.** It reuses the existing jumpbox for the same stack instead of creating a duplicate.
- **`instance never came Online in SSM`:** the consumer VPC has no SSM path. Add `ssm` / `ssmmessages` / `ec2messages` interface endpoints (or NAT) to that VPC, or switch to `ACCESS_MODE=ssh`, then re-run.
- **Bootstrap failed fetching packages:** either `CLOUDSMITH_API_KEY` is wrong or expired, or the consumer VPC cannot reach `dl.cloudsmith.io` / `pypi.org`. Check the token and that the subnet has a NAT path, then re-run.
- **`401` from the API:** the API key is wrong, revoked or expired. Create a new one in the portal.
- **Connection timeout or TLS error:** check that the jumpbox is in a consumer VPC of this stack (`CONSUMER_VPCE_ID`), and that `getent hosts <PlatformApiHostName>` on the jumpbox returns the endpoint's private IP.
- **Cannot SSH to the jumpbox (SSH mode):** port 22 is open only to `SSH_CIDR` (your detected IP at start time). If your IP changed, re-run with `SSH_CIDR=<your-ip>/32`, or set `SSH_SUBNET_ID` to a reachable public subnet.
- **Cost:** the jumpbox is a small instance that exists only between `start` and `stop`. Always run `stop` when finished.
- **`start` left a jumpbox running but you closed the terminal:** re-run `start` to reopen the shell to the same instance, or run `stop-model-test.sh` to clean it up.
