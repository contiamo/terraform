resource "aws_s3_bucket" "traces" {
  bucket = var.bucket_name
  tags   = var.tags
}

resource "aws_s3_bucket_public_access_block" "traces" {
  bucket                  = aws_s3_bucket.traces.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "traces" {
  bucket = aws_s3_bucket.traces.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# No versioning: a deleted trace must be gone, not kept as an old version.
# Tempo applies the retention itself; this rule is the backstop.
resource "aws_s3_bucket_lifecycle_configuration" "traces" {
  bucket = aws_s3_bucket.traces.id

  rule {
    id     = "expire-traces"
    status = "Enabled"

    filter {}

    expiration {
      days = var.retention_days + 7
    }

    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

resource "aws_s3_bucket_policy" "traces" {
  depends_on = [aws_s3_bucket_public_access_block.traces]
  bucket     = aws_s3_bucket.traces.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.traces.arn, "${aws_s3_bucket.traces.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}

resource "aws_iam_role" "tempo" {
  name_prefix = "tempo-traces-"
  description = "Tempo on ${var.cluster_name}: read and write the trace bucket"
  tags        = var.tags

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "pods.eks.amazonaws.com" }
      Action    = ["sts:AssumeRole", "sts:TagSession"]
    }]
  })
}

# The actions Tempo documents:
# https://grafana.com/docs/tempo/latest/configuration/hosted-storage/s3/
resource "aws_iam_role_policy" "tempo" {
  name = "trace-bucket"
  role = aws_iam_role.tempo.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket"]
        Resource = aws_s3_bucket.traces.arn
      },
      {
        Effect = "Allow"
        Action = [
          "s3:GetObject",
          "s3:PutObject",
          "s3:DeleteObject",
          "s3:GetObjectTagging",
          "s3:PutObjectTagging",
        ]
        Resource = "${aws_s3_bucket.traces.arn}/*"
      },
    ]
  })
}

resource "aws_eks_pod_identity_association" "tempo" {
  cluster_name    = var.cluster_name
  namespace       = kubernetes_namespace_v1.tracing.metadata[0].name
  service_account = local.tempo_name
  role_arn        = aws_iam_role.tempo.arn
  tags            = var.tags
}
