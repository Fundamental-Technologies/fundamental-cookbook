# Image Bundle Guide

> **Optional path:** By default, the platform loads all images into your own ECR at deploy time. Use this guide only when your security process requires scanning or loading images yourself before deployment. After loading the images, deploy with `SkipImageImport=true`.

These are the same images the importer Lambda loads. A release has two image lists, infra and app; load both.

## How a release is stored

Each release is a folder in Fundamental's bundle bucket for your deployment region, `fundamental-ec2-marketplace-bundles-<REGION>`, which your account can read:

| Object | What it is |
|--------|------------|
| `<release>/infra-images.json` | The infra images: CRDs, infrastructure, the Helm deployer and third-party images |
| `<release>/app-images.json` | The application images |
| `<release>/restore-bundle.sh` | The loader script |
| `blobs/sha256-<digest>.tar` | One archive per image, shared by every release that uses it |

Each entry of an `*-images.json` file gives the image path and tag (`ref`), its digest, and the archive that holds it (`blob`). An archive unpacks to a standard OCI layout in an `oci/` folder.

## Prerequisites

- AWS CLI installed and configured for your account, in the deployment region
- `crane` (see Step 1) and `python3`
- IAM permissions to read the bundle bucket, create ECR repositories and push images (`ecr:CreateRepository`, `ecr:SetRepositoryPolicy`, `ecr:DescribeImages`, `ecr:GetAuthorizationToken`, and the layer/put-image actions)
- The release to load, for example `4.0.0`

## Step 1: Install crane

`crane` copies OCI images between registries and local layouts without a Docker daemon. The loader script uses it.

**macOS:**

```bash
brew install crane
```

**Linux:**

```bash
VERSION=v0.20.2
curl -fsSL -o crane.tar.gz \
  "https://github.com/google/go-containerregistry/releases/download/${VERSION}/go-containerregistry_Linux_x86_64.tar.gz"
sudo tar -xzf crane.tar.gz -C /usr/local/bin crane
```

**Windows:** run the loader from WSL or a Linux host; it is a bash script.

Verify:

```bash
crane version
```

## Step 2: Download the loader and the image lists

```bash
export RELEASE=4.0.0
export REGION=<REGION>          # e.g. us-west-1
export BUNDLE_BUCKET=fundamental-ec2-marketplace-bundles-${REGION}

mkdir -p release-${RELEASE} && cd release-${RELEASE}
aws s3 cp s3://${BUNDLE_BUCKET}/${RELEASE}/restore-bundle.sh .
aws s3 cp s3://${BUNDLE_BUCKET}/${RELEASE}/infra-images.json .
aws s3 cp s3://${BUNDLE_BUCKET}/${RELEASE}/app-images.json .
chmod +x restore-bundle.sh
```

## Step 3: (Optional) Scan the images

Download each image archive and scan its OCI layout before anything is pushed. For example, with Trivy:

```bash
for list in infra-images.json app-images.json; do
  python3 -c "import json,sys; [print(i['ref'], i['blob']) for i in json.load(open(sys.argv[1]))['images']]" "$list" |
  while read -r ref blob; do
    dir="images/$(echo "$ref" | tr '/:' '__')"
    mkdir -p "$dir"
    aws s3 cp --only-show-errors "s3://${BUNDLE_BUCKET}/${blob}" "$dir/image.tar"
    tar -xf "$dir/image.tar" -C "$dir" && rm "$dir/image.tar"
    trivy image --input "$dir/oci" || true
  done
done
```

Use whichever scanner your organization standardizes on (Trivy, Grype, Amazon Inspector after push, etc.). Proceed only once the images meet your policy. Together the two lists hold several GiB of images.

## Step 4: Load the images into your ECR

`restore-bundle.sh` logs `crane` in to your ECR, creates each repository, and pushes every image of a list, keeping its path and tag. An image already in your registry with the same digest is skipped, so you can run it again after an interruption. Run it for **both** lists into the **same** registry. Pass the **full registry URI including the `/fundamental` prefix**: this is the value you give CloudFormation as `ImageRegistryUri`.

```bash
export ACCOUNT_ID=<ACCOUNT_ID>
export REGISTRY_URI=${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com/fundamental

./restore-bundle.sh --images-json s3://${BUNDLE_BUCKET}/${RELEASE}/infra-images.json \
  --registry-uri ${REGISTRY_URI} --region ${REGION}

./restore-bundle.sh --images-json s3://${BUNDLE_BUCKET}/${RELEASE}/app-images.json \
  --registry-uri ${REGISTRY_URI} --region ${REGION}
```

The loader reads each image from the bundle bucket, so what it pushes is exactly what you scanned in Step 3. Each image lands at `<ACCOUNT_ID>.dkr.ecr.<REGION>.amazonaws.com/fundamental/<path>:<tag>`. When it finishes, the script prints the `ImageRegistryUri` and `SkipImageImport` values to set.

## Step 5: Verify the images were pushed

```bash
aws ecr describe-repositories \
  --region $REGION \
  --query 'repositories[?starts_with(repositoryName, `fundamental/`)].repositoryName' \
  --output table
```

You should see one `fundamental/*` repository for each `ref` in the two image lists, each with its tag.

## Step 6: Deploy with the importer skipped

When you launch (or upgrade) the CloudFormation stack, set:

| Parameter | Value |
|-----------|-------|
| `ReleaseVersion` | The release you loaded, e.g. `4.0.0` |
| `SkipImageImport` | `true` |
| `ImageRegistryUri` | `<ACCOUNT_ID>.dkr.ecr.<REGION>.amazonaws.com/fundamental` |

For example, `ImageRegistryUri = 123456789012.dkr.ecr.us-west-1.amazonaws.com/fundamental`.

Every image reference is built as `${ImageRegistryUri}/<path>:<tag>`, so each one resolves to exactly where `restore-bundle.sh` placed it. With `SkipImageImport=true`, the stack does not run the importer Lambda and deploys from your pre-loaded registry.

> **On upgrade:** repeat Steps 2-5 with the new release, then update the stack with the new `ReleaseVersion`. Images the two releases share are skipped. See the [Upgrade Guide](./update-guide.md).
