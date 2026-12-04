locals {
  obs_days = { evidence = 365, results = 7 }
  obs_names = {
    for k in keys(local.obs_days) : k => "app-monitor-${k}-${local.account_id}-${var.region}"
  }
  obs_arns = { for k, name in local.obs_names : k => "arn:aws:s3:::${name}" }
  obs_tls = {
    for k, arn in local.obs_arns : k => {
      Sid       = "DenyInsecureTransport"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [arn, "${arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }
  }
  obs_flow_uri  = "s3://${local.obs_names.evidence}/flow/AWSLogs/${local.account_id}/vpcflowlogs/${var.region}/"
  obs_log_src   = "arn:aws:logs:${var.region}:${local.account_id}:*"
  obs_trail     = "app-management-events"
  obs_trail_arn = "arn:aws:cloudtrail:${var.region}:${local.account_id}:trail/${local.obs_trail}"
  # Ordered pairs: AWS log token, Athena column. Keep '-' sentinels as strings.
  obs_fields = [
    ["version", "version"], ["account-id", "account_id"], ["interface-id", "interface_id"],
    ["srcaddr", "srcaddr"], ["dstaddr", "dstaddr"], ["srcport", "srcport"],
    ["dstport", "dstport"], ["protocol", "protocol"], ["packets", "packets"],
    ["bytes", "byte_count"], ["start", "start_epoch"], ["end", "end_epoch"],
    ["action", "action"], ["log-status", "log_status"]
  ]
  obs_alarm     = "app-unhealthy-targets"
  obs_alarm_arn = "arn:aws:cloudwatch:${var.region}:${local.account_id}:alarm:${local.obs_alarm}"
  obs_topic     = "app-target-health"
  obs_topic_arn = "arn:aws:sns:${var.region}:${local.account_id}:${local.obs_topic}"
  obs_queue     = "app-target-health-inbox"
  obs_queue_arn = "arn:aws:sqs:${var.region}:${local.account_id}:${local.obs_queue}"
  obs_sns_log   = "sns/${var.region}/${local.account_id}/${local.obs_topic}"
}

resource "aws_s3_bucket" "obs" {
  for_each      = local.obs_names
  bucket        = each.value
  force_destroy = false
}

resource "aws_s3_bucket_public_access_block" "obs" {
  for_each                = aws_s3_bucket.obs
  bucket                  = each.value.bucket
  block_public_acls       = true
  ignore_public_acls      = true
  block_public_policy     = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "obs" {
  for_each = aws_s3_bucket.obs
  bucket   = each.value.bucket
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "obs" {
  for_each = aws_s3_bucket.obs
  bucket   = each.value.bucket
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_versioning" "obs" {
  for_each = aws_s3_bucket.obs
  bucket   = each.value.bucket
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "obs" {
  for_each = aws_s3_bucket_versioning.obs
  bucket   = each.value.bucket
  rule {
    id     = "retain-objects"
    status = "Enabled"
    filter {}
    expiration {
      days = local.obs_days[each.key]
    }
    noncurrent_version_expiration {
      noncurrent_days = each.key == "evidence" ? 30 : 1
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
  rule {
    id     = "remove-empty-delete-markers"
    status = "Enabled"
    filter {}
    expiration {
      expired_object_delete_marker = true
    }
  }
}

# One complete evidence policy, installed before either delivery resource.
# Ownership enforcement accepts writes with the bucket-owner-full-control ACL.
resource "aws_s3_bucket_policy" "obs_evidence" {
  bucket = aws_s3_bucket.obs["evidence"].bucket
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      local.obs_tls.evidence,
      {
        Sid       = "AWSLogDeliveryAclCheck"
        Effect    = "Allow"
        Principal = { Service = "delivery.logs.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = local.obs_arns.evidence
        Condition = {
          StringEquals = { "aws:SourceAccount" = local.account_id }
          ArnLike      = { "aws:SourceArn" = local.obs_log_src }
        }
      },
      {
        Sid       = "AWSLogDeliveryWrite"
        Effect    = "Allow"
        Principal = { Service = "delivery.logs.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${local.obs_arns.evidence}/flow/AWSLogs/${local.account_id}/*"
        Condition = {
          StringEquals = {
            "aws:SourceAccount" = local.account_id
            "s3:x-amz-acl"      = "bucket-owner-full-control"
          }
          ArnLike = { "aws:SourceArn" = local.obs_log_src }
        }
      },
      {
        Sid       = "AWSCloudTrailAclCheck"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = local.obs_arns.evidence
        Condition = { StringEquals = { "aws:SourceArn" = local.obs_trail_arn } }
      },
      {
        Sid       = "AWSCloudTrailWrite"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${local.obs_arns.evidence}/audit/AWSLogs/${local.account_id}/*"
        Condition = {
          StringEquals = {
            "aws:SourceArn" = local.obs_trail_arn
            "s3:x-amz-acl"  = "bucket-owner-full-control"
          }
        }
      }
    ]
  })
  depends_on = [aws_s3_bucket_public_access_block.obs, aws_s3_bucket_ownership_controls.obs]
}

resource "aws_s3_bucket_policy" "obs_results" {
  bucket = aws_s3_bucket.obs["results"].bucket
  policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [local.obs_tls.results]
  })
  depends_on = [aws_s3_bucket_public_access_block.obs, aws_s3_bucket_ownership_controls.obs]
}

resource "aws_flow_log" "obs" {
  vpc_id                   = aws_vpc.main.id
  traffic_type             = "ALL"
  log_destination_type     = "s3"
  log_destination          = "${local.obs_arns.evidence}/flow/"
  max_aggregation_interval = 60
  log_format               = join(" ", [for field in local.obs_fields : format("$${%s}", field[0])])
  destination_options {
    file_format                = "plain-text"
    hive_compatible_partitions = false
    per_hour_partition         = false
  }
  depends_on = [aws_s3_bucket_policy.obs_evidence, aws_s3_bucket_server_side_encryption_configuration.obs, aws_s3_bucket_lifecycle_configuration.obs]
}

resource "aws_cloudtrail" "obs" {
  name                          = local.obs_trail
  s3_bucket_name                = aws_s3_bucket.obs["evidence"].bucket
  s3_key_prefix                 = "audit"
  is_multi_region_trail         = false
  include_global_service_events = true
  enable_logging                = true
  enable_log_file_validation    = true
  event_selector {
    read_write_type           = "All"
    include_management_events = true
  }
  depends_on = [aws_s3_bucket_policy.obs_evidence, aws_s3_bucket_server_side_encryption_configuration.obs, aws_s3_bucket_lifecycle_configuration.obs]
}

resource "aws_glue_catalog_database" "obs" {
  name       = "app_network_evidence"
  catalog_id = local.account_id
}

resource "aws_glue_catalog_table" "obs" {
  name          = "vpc_flow_records"
  catalog_id    = local.account_id
  database_name = aws_glue_catalog_database.obs.name
  table_type    = "EXTERNAL_TABLE"
  parameters = {
    EXTERNAL                            = "TRUE"
    "skip.header.line.count"            = "1"
    "projection.enabled"                = "true"
    "projection.day_path.type"          = "date"
    "projection.day_path.format"        = "yyyy/MM/dd"
    "projection.day_path.range"         = "2020/01/01,NOW"
    "projection.day_path.interval"      = "1"
    "projection.day_path.interval.unit" = "DAYS"
    "storage.location.template"         = "${local.obs_flow_uri}$${day_path}/"
  }
  partition_keys {
    name = "day_path"
    type = "string"
  }
  storage_descriptor {
    location      = local.obs_flow_uri
    input_format  = "org.apache.hadoop.mapred.TextInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.HiveIgnoreKeyTextOutputFormat"
    ser_de_info {
      name                  = "space_delimited"
      serialization_library = "org.apache.hadoop.hive.serde2.lazy.LazySimpleSerDe"
      parameters            = { "field.delim" = " " }
    }
    dynamic "columns" {
      for_each = local.obs_fields
      content {
        name = columns.value[1]
        type = "string"
      }
    }
  }
}

resource "aws_athena_workgroup" "obs" {
  name          = "app-evidence-review"
  state         = "ENABLED"
  force_destroy = false
  configuration {
    enforce_workgroup_configuration    = true
    publish_cloudwatch_metrics_enabled = true
    bytes_scanned_cutoff_per_query     = 67108864
    result_configuration {
      output_location       = "s3://${aws_s3_bucket.obs["results"].bucket}/query-results/"
      expected_bucket_owner = local.account_id
      encryption_configuration {
        encryption_option = "SSE_S3"
      }
    }
  }
  depends_on = [aws_s3_bucket_policy.obs_results, aws_s3_bucket_server_side_encryption_configuration.obs, aws_s3_bucket_lifecycle_configuration.obs]
}

resource "aws_athena_named_query" "obs_rejects" {
  name      = "Rejected traffic by interface yesterday UTC"
  database  = aws_glue_catalog_database.obs.name
  workgroup = aws_athena_workgroup.obs.name
  query     = <<-SQL
    SELECT interface_id, srcaddr, dstaddr, dstport, count(*) AS rejected_records
    FROM "${aws_glue_catalog_table.obs.name}"
    WHERE day_path = date_format((current_timestamp AT TIME ZONE 'UTC') - INTERVAL '1' DAY, '%Y/%m/%d')
      AND action = 'REJECT' AND log_status = 'OK'
    GROUP BY interface_id, srcaddr, dstaddr, dstport
    ORDER BY rejected_records DESC
    LIMIT 50
  SQL
}

resource "aws_cloudwatch_log_group" "obs_delivery" {
  for_each          = toset([local.obs_sns_log, "${local.obs_sns_log}/Failure"])
  name              = each.value
  retention_in_days = 30
}

resource "aws_iam_role" "obs_feedback" {
  name = "app-sns-delivery-logs"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "sns.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "obs_feedback" {
  name = "record-delivery-status"
  role = aws_iam_role.obs_feedback.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogGroup", "logs:PutMetricFilter", "logs:PutRetentionPolicy"]
        Resource = [for g in aws_cloudwatch_log_group.obs_delivery : "${g.arn}:*"]
      },
      {
        Effect   = "Allow"
        Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
        Resource = [for g in aws_cloudwatch_log_group.obs_delivery : "${g.arn}:log-stream:*"]
      }
    ]
  })
}

resource "aws_sns_topic" "obs" {
  name                             = local.obs_topic
  sqs_success_feedback_sample_rate = 100
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "PublishTargetHealth"
      Effect    = "Allow"
      Principal = { Service = "cloudwatch.amazonaws.com" }
      Action    = "sns:Publish"
      Resource  = local.obs_topic_arn
      Condition = {
        ArnEquals    = { "aws:SourceArn" = local.obs_alarm_arn }
        StringEquals = { "aws:SourceAccount" = local.account_id }
      }
    }]
  })
  depends_on = [aws_iam_role_policy.obs_feedback]
}

resource "aws_sqs_queue" "obs" {
  name                      = local.obs_queue
  sqs_managed_sse_enabled   = true
  message_retention_seconds = 1209600
}

resource "aws_sqs_queue_policy" "obs" {
  queue_url = aws_sqs_queue.obs.url
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AcceptTargetHealthTopic"
      Effect    = "Allow"
      Principal = { Service = "sns.amazonaws.com" }
      Action    = "sqs:SendMessage"
      Resource  = local.obs_queue_arn
      Condition = { ArnEquals = { "aws:SourceArn" = local.obs_topic_arn } }
    }]
  })
}

resource "aws_sns_topic_subscription" "obs_inbox" {
  topic_arn  = aws_sns_topic.obs.arn
  protocol   = "sqs"
  endpoint   = aws_sqs_queue.obs.arn
  depends_on = [aws_sqs_queue_policy.obs]
}

resource "aws_cloudwatch_metric_alarm" "obs" {
  alarm_name          = local.obs_alarm
  alarm_description   = "Check target health and Auto Scaling group ${aws_autoscaling_group.app.name} activity."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "missing"
  dimensions = {
    LoadBalancer = aws_lb.app.arn_suffix
    TargetGroup  = aws_lb_target_group.app.arn_suffix
  }
  actions_enabled = true
  alarm_actions   = [local.obs_topic_arn]
  ok_actions      = [local.obs_topic_arn]
  depends_on      = [aws_sns_topic_subscription.obs_inbox]
}

resource "aws_security_group" "quarantine" {
  name        = "app-quarantine"
  description = "No network rules; manual incident response only"
  vpc_id      = aws_vpc.main.id
  ingress     = []
  egress      = []
}
