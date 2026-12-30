# Fundamental Platform - AWS Marketplace

Deploy the Fundamental Platform into your AWS environment via AWS Marketplace and CloudFormation.

## Customer guides

| Resource | Description |
|----------|-------------|
| [Deployment Guide](deployment-guide.md) | Step-by-step instructions for deploying and connecting to the platform (4.x) |
| [Parameters Reference](parameters-reference.md) | Every CloudFormation parameter (required + optional) with defaults, plus a ready-to-edit `params.json` for CLI deploys |
| [Upgrade Guide](update-guide.md) | In-place updates to a new release or template, recovery from a failed update, and moving from 2.x to 4.x |
| [Image Bundle Guide](image-bundle-guide.md) | Optional: load a release's images into your own ECR yourself (to pre-scan them first). By default the platform loads them automatically. |
| [CloudFormation Deploy Role](cloudformation-deploy-role/) | IAM service role for deploying the platform |
| [Cluster Debug Access](cluster-debug-access/) | Temporary `kubectl` access to the private EKS cluster over AWS Systems Manager (no SSH, VPN, or NAT) |
| [Delete a Deployment](delete-deployment/) | Script and guide to delete a deployment, including the buckets, volumes and container images the stack leaves behind |
