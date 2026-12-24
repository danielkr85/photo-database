# S3 setup for the photo library

All media lives in **one private bucket**. Nobody gets public access: photo-service checks who may see an item, then
hands the browser short-lived presigned URLs. Uploads go from the browser straight to S3 with presigned multipart
URLs, so large videos never pass through Caddy or Spring.

```
originals/{yyyy}/{mm}/{uuid}.{ext}     the uploaded files, untouched (Intelligent-Tiering)
derivatives/{uuid}/{kind}.{ext}        thumb.webp, preview.webp, poster.webp, playback.mp4
database-backups/daily|monthly/        nightly pg_dump files written by scripts/backup.sh, never by the app
```

Object keys never contain file names, user names or tags.

## 1. Create the bucket (AWS CLI)

Replace `BUCKET` and `REGION`. Bucket names are global, so pick something unique such as `<you>-photo-library`.

```bash
aws s3api create-bucket --bucket BUCKET --region REGION \
    --create-bucket-configuration LocationConstraint=REGION   # omit this line for us-east-1

# No public access, ever.
aws s3api put-public-access-block --bucket BUCKET --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true

# Objects are owned by the bucket owner; ACLs are disabled.
aws s3api put-bucket-ownership-controls --bucket BUCKET \
    --ownership-controls 'Rules=[{ObjectOwnership=BucketOwnerEnforced}]'

# Encryption at rest (SSE-S3; free).
aws s3api put-bucket-encryption --bucket BUCKET --server-side-encryption-configuration \
    '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"},"BucketKeyEnabled":true}]}'

# Versioning: an accidental delete or overwrite can be undone for 30 days (see lifecycle.json).
aws s3api put-bucket-versioning --bucket BUCKET --versioning-configuration Status=Enabled
```

## 2. CORS (browser uploads and playback)

Edit `cors.json`: replace `photos.example.com` with your `DOMAIN`. Keep `http://localhost:4200` only on a
development bucket. `ETag` must be exposed, because the browser reports each uploaded part's ETag to the API to
complete a multipart upload.

```bash
aws s3api put-bucket-cors --bucket BUCKET --cors-configuration file://cors.json
```

## 3. Lifecycle

`lifecycle.json`:
- aborts multipart uploads that were never completed (closed tabs) after 7 days, so their parts stop costing money;
- moves originals to Intelligent-Tiering, which moves rarely viewed files to cheaper tiers with no retrieval fee;
- removes old versions 30 days after they were replaced or deleted.

```bash
aws s3api put-bucket-lifecycle-configuration --bucket BUCKET --lifecycle-configuration file://lifecycle.json
```

## 4. IAM user for photo-service

Edit `iam-policy.json`: replace `BUCKET_NAME`. `BACKFILL_BUCKET_NAME` is an older bucket you want to scan and import
from (read-only; reading tags lets a scan use a saved `modification_time` tag as the date of files without one);
delete that statement if you have none.

```bash
aws iam create-user --user-name photo-service
aws iam put-user-policy --user-name photo-service --policy-name photo-library \
    --policy-document file://iam-policy.json
aws iam create-access-key --user-name photo-service   # put the keys in ../.env (AWS_ACCESS_KEY_ID / _SECRET_)
```

The policy does not include `s3:PutBucket*`: the service can't loosen the bucket's settings, even if it is
compromised.

## 5. Content Security Policy

The browser loads images and video directly from S3 and uploads to it, so the edge site's CSP must allow the bucket
origin `https://BUCKET.s3.REGION.amazonaws.com` in `img-src`, `media-src` and `connect-src`
(see `edge/sites/photos.caddy`).

## Costs (rough, us-east-1)

- Storage: about $0.023/GB-month in the frequent tier, falling to about $0.0125 (infrequent access) and $0.004
  (archive instant access) for untouched originals.
- Egress to the internet: about $0.09/GB after the first 100 GB/month, which is free. Browsing mostly loads
  thumbnails (~30 KB) and previews (~300 KB), so the full originals are only fetched on download or video
  playback.
