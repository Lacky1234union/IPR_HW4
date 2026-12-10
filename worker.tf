locals {
  worker_files = ["worker.py", "common.py", "metadata.py", "start_worker.py", "requirements.txt"]
  worker_env   = merge(local.runtime_env, { SECRET_ID = yandex_lockbox_secret.runtime["worker"].id })
}

resource "yandex_compute_instance_group" "workers" {
  name               = "${var.name}-workers"
  service_account_id = yandex_iam_service_account.queue["group"].id
  instance_template {
    platform_id        = "standard-v3"
    service_account_id = yandex_iam_service_account.queue["worker"].id
    resources {
      cores         = 2
      memory        = 2
      core_fraction = 20
    }
    boot_disk {
      initialize_params {
        image_id = data.yandex_compute_image.ubuntu.id
        size     = 10
      }
    }
    network_interface {
      network_id         = yandex_vpc_network.lab.id
      subnet_ids         = [yandex_vpc_subnet.private.id]
      security_group_ids = [yandex_vpc_security_group.worker.id]
      nat                = false
    }
    scheduling_policy {
      preemptible = true
    }
    metadata = {
      ssh-keys = local.ssh_metadata
      user-data = "#cloud-config\n${yamlencode({
        write_files = concat(
          [for name in local.worker_files : { path = "/opt/hw4/${name}", content = file("${path.module}/app/${name}") }],
          [
            { path = "/etc/hw4-worker.env", content = join("\n", [for key, value in local.worker_env : "${key}=${value}"]) },
            { path = "/usr/local/bin/hw4-worker-setup", permissions = "0755", content = <<-SCRIPT
              #!/bin/sh
              set -eu
              export DEBIAN_FRONTEND=noninteractive
              apt-get -o Acquire::Retries=3 update
              apt-get -o Acquire::Retries=3 install -y python3-venv
              python3 -m venv /opt/hw4/.venv
              /opt/hw4/.venv/bin/pip install -r /opt/hw4/requirements.txt
              touch /opt/hw4/ready
            SCRIPT
            },
            { path = "/etc/systemd/system/hw4-worker.service", content = <<-UNIT
              [Unit]
              Description=HW4 queue worker
              Wants=network-online.target
              After=network-online.target
              StartLimitIntervalSec=0
              [Service]
              User=nobody
              EnvironmentFile=/etc/hw4-worker.env
              ExecStartPre=+/bin/sh -c 'test -f /opt/hw4/ready || /usr/local/bin/hw4-worker-setup'
              ExecStart=/opt/hw4/.venv/bin/python /opt/hw4/start_worker.py
              Restart=on-failure
              RestartSec=10
              TimeoutStartSec=300
              TimeoutStopSec=35
              [Install]
              WantedBy=multi-user.target
            UNIT
            }
          ]
        )
        runcmd = [["systemctl", "enable", "--now", "--no-block", "hw4-worker"]]
      })}"
    }
  }
  allocation_policy {
    zones = [var.zone]
  }
  deploy_policy {
    max_unavailable = 1
    max_expansion   = 0
  }
  scale_policy {
    auto_scale {
      auto_scale_type        = "REGIONAL"
      initial_size           = 1
      min_zone_size          = 1
      max_size               = 3
      measurement_duration   = 60
      warmup_duration        = 120
      stabilization_duration = 180
      custom_rule {
        rule_type   = "WORKLOAD"
        metric_type = "GAUGE"
        metric_name = "queue.messages.stored_count"
        service     = "message-queue"
        labels      = { queue = yandex_message_queue.tasks.name }
        target      = 5
      }
    }
  }
  depends_on = [
    yandex_resourcemanager_folder_iam_member.queue,
    yandex_iam_service_account_iam_member.assign_worker,
    yandex_lockbox_secret_version.runtime,
    yandex_lockbox_secret_iam_member.runtime,
    yandex_storage_bucket_iam_binding.runtime,
  ]
}

output "worker_group_id" {
  value = yandex_compute_instance_group.workers.id
}
