# Upgrade Guide

## Upgrading a Fundamental Platform Deployment (4.x)

This guide covers how to upgrade a Fundamental Platform deployment that was deployed via AWS Marketplace and CloudFormation.

Upgrades are applied **in place** as a CloudFormation **stack update** on your running stack, with no EC2 or EKS-node replacement in the common case.

---

## Versions

- **Release** (`ReleaseVersion`, for example `4.0.0`): the charts, container images and model versions the platform runs. A release is published once and never changes; a fix ships as a new release.
- **Template**: the CloudFormation template that creates the AWS infrastructure. Templates are versioned on their own. You get the current template URL from the Marketplace **Launch CloudFormation** page.

Most upgrades change only the release. When an upgrade also needs a new template, Fundamental tells you.

---

## In-place update

Two cases are covered, both applied as a CloudFormation **stack update** on your running stack:

- **New release, same template.** Set `ReleaseVersion` to the new release with **Use existing template**. The image importer loads the new release into your ECR, then the Helm deployer upgrades the Kubernetes workloads to it. No EC2 instance or EKS node is replaced.
- **New release and new template.** Apply the new template with **Replace existing template** and set `ReleaseVersion` in the same update. In the common case this is still an in-place update, and CloudFormation changes only the resources that differ.

### Nexus version

With `NexusVersion` empty, the deployment runs the newest Nexus version in the release, so an upgrade can also change the model. To keep the one you run today, set `NexusVersion` to it in the same update. The stack output `ResolvedNexusVersion` shows which one that is. Nexus `1.7` is supported only on the `p5en.48xlarge` GPU type.

If your GPU type is `g4dn.8xlarge`, set `NexusVersion` to `3.0` in the same update. Nexus `4.0` and newer run out of memory on it, and only templates `4.2.1` and newer refuse that combination.

A deployment serves one Nexus version at a time. A model you trained on one version is used with that version: after a change, train your models again, or set `NexusVersion` back to use the earlier ones.

### Steps (Console)

1. *(Pre-scan / `SkipImageImport=true` customers only)* load the new release into your ECR first, per the [Image Bundle Guide](./image-bundle-guide.md).

2. **AWS CloudFormation Console** - your Fundamental Platform stack - **Update**. Choose **Use existing template**, or **Replace existing template** and paste the new template URL when Fundamental provides one. Click **Next**.

3. Set `ReleaseVersion` to the new release. For a template update, also set any new parameters and the new `AmiId` if Fundamental provides one. *(Pre-scan customers: leave `SkipImageImport=true`.)*

4. Click **Next** through the screens, review the change set, then **Submit**.

5. Monitor the **Events** tab until `UPDATE_COMPLETE`. The importer log `/aws/lambda/<DeploymentName>-image-importer` shows the new images being loaded; then the charts roll.

### Steps (AWS CLI)

Keep every other parameter at its current value and change only `ReleaseVersion`:

```bash
aws cloudformation describe-stacks --stack-name <your-stack-name> --region "$DEPLOYMENT_REGION" \
  --query 'Stacks[0].Parameters[].ParameterKey' --output text
```

```bash
aws cloudformation update-stack \
  --stack-name <your-stack-name> \
  --region "$DEPLOYMENT_REGION" \
  --use-previous-template \
  --parameters ParameterKey=ReleaseVersion,ParameterValue=<new-release> \
               ParameterKey=<OtherParameter>,UsePreviousValue=true \
  --capabilities CAPABILITY_NAMED_IAM CAPABILITY_AUTO_EXPAND \
  --role-arn arn:aws:iam::<ACCOUNT_ID>:role/FundamentalPlatform-CFServiceRole
```

List every other parameter from the first command with `UsePreviousValue=true`; a parameter you leave out returns to its template default. For a new template, replace `--use-previous-template` with `--template-url "<NEW_TEMPLATE_URL>"`.

> **Note:** A release-only update does not touch the EC2 compute tiers or the EKS control plane, only the image import and the Kubernetes workloads.

---

## If an update fails

CloudFormation rolls a failed update back to the previous release and template on its own. The stack ends in `UPDATE_ROLLBACK_COMPLETE` and keeps running the version it ran before. Check the first `FAILED` event for the cause:

```bash
aws cloudformation describe-stack-events --stack-name <your-stack-name> --region "$DEPLOYMENT_REGION" \
  --query 'StackEvents[?contains(ResourceStatus, `FAILED`)].[Timestamp,LogicalResourceId,ResourceStatusReason]' --output table
```

If the stack ends in `UPDATE_ROLLBACK_FAILED`, the rollback itself could not finish. Do not delete the stack. Send Fundamental the failed events above, and resume the rollback once the cause is understood:

```bash
aws cloudformation continue-update-rollback --stack-name <your-stack-name> --region "$DEPLOYMENT_REGION" \
  --role-arn arn:aws:iam::<ACCOUNT_ID>:role/FundamentalPlatform-CFServiceRole
```

---

## Moving from 2.x to 4.x

A 2.x stack selects its version with two parameters, `FunInfraBundleVersion` and `FunAppBundleVersion`. In 4.x both are replaced by `ReleaseVersion`, so moving to 4.x changes the template and the release in one update. Please contact Fundamental before you start: we confirm the release, the template URL and the AMI for your region with you.

1. Refresh the deploy role: re-run `cloudformation-deploy-role/create-role.sh` from the cookbook, or re-apply the policy files in `cloudformation-deploy-role/policies/`. An update with an outdated role fails with `AccessDenied`.
2. Update the stack with **Replace existing template** and the 4.x template URL. Set `ReleaseVersion`, and `AmiId` if Fundamental gives you a new one. `FunInfraBundleVersion` and `FunAppBundleVersion` no longer appear. To keep the model a 2.x stack runs, set `NexusVersion` to `3.0`; see [Nexus version](#nexus-version).
3. Follow the rest of the steps above.
