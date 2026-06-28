locals {

  configure_script = templatefile("${path.module}/templates/configureNexus.sh.tpl",
    {
      ebs_data_volume = var.ebs_data_volume
      export          = var.ebs_data_volume ? "null" : aws_efs_file_system.this[0].id
      license_secret  = var.license_secret
      mount_point     = "/opt/nexus/sonatype-work"
      region          = data.aws_region.current.name
      volume_id       = var.ebs_data_volume ? aws_ebs_volume.data[0].id : "null"
    }
  )
}

data "aws_region" "current" {
}

data "cloudinit_config" "this" {

  part {
    content_type = "text/x-shellscript"
    content      = local.configure_script
  }

  part {
    content_type = "text/x-shellscript"
    content      = var.asg_additional_user_data
  }
}

resource "aws_autoscaling_group" "this" {
  name_prefix               = var.name
  desired_capacity          = var.asg_desired_capacity
  health_check_grace_period = 600
  health_check_type         = "ELB"
  force_delete              = false
  max_size                  = var.asg_max_size
  min_size                  = var.asg_min_size
  wait_for_capacity_timeout = "15m"
  vpc_zone_identifier       = var.asg_subnets

  launch_template {
    id      = aws_launch_template.this.id
    version = aws_launch_template.this.latest_version
  }

  enabled_metrics = var.enabled_metrics

  target_group_arns = concat(
    var.asg_additional_target_group_arns,
    [aws_lb_target_group.this.arn],
    aws_lb_target_group.additional_this.*.arn
  )

  tag {
    key                 = "Name"
    value               = var.name
    propagate_at_launch = true
  }
  tag {
    key                 = "VolumeKey"
    propagate_at_launch = true
    value               = var.volume_key
  }

  dynamic "tag" {
    for_each = var.tags

    content {
      key                 = tag.key
      value               = tag.value
      propagate_at_launch = true
    }
  }

  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_ebs_volume" "data" {
  count = var.ebs_data_volume ? 1 : 0

  availability_zone = var.availability_zone
  encrypted         = true
  size              = var.ebs_volume_snapshot_id == "" ? var.ebs_volume_size : null
  snapshot_id       = var.ebs_volume_snapshot_id == "" ? null : var.ebs_volume_snapshot_id

  tags = merge(var.tags,
    {
      Name      = var.volume_key,
      VolumeKey = var.volume_key
    }
  )
}

locals {
  combined_user_data = "${data.cloudinit_config.this.rendered}\n${var.additional_user_data}"
}

resource "aws_launch_template" "this" {
  name_prefix   = var.name
  image_id      = var.ami_id
  instance_type = var.asg_instance_type
  key_name      = var.asg_key_name
  user_data     = base64encode(local.combined_user_data)

  iam_instance_profile {
    name = aws_iam_instance_profile.this.name
  }

  monitoring {
    enabled = true
  }

  # Enforce IMDSv2 (required by Amazon Linux 2023 AMIs)
  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  network_interfaces {
    associate_public_ip_address = false

    security_groups = concat(
      var.asg_additional_security_groups,
      [aws_security_group.this.id],
    )
  }

  block_device_mappings {
    device_name = "/dev/xvda"

    ebs {
      encrypted   = tostring(var.root_volume_encryption)
      volume_type = var.root_volume_type
      volume_size = var.root_volume_size
    }
  }

  lifecycle {
    create_before_destroy = true
  }
}
