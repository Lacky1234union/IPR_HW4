data "yandex_compute_image" "ubuntu" {
  family = "ubuntu-2404-lts"
}

locals {
  ssh_metadata = "ubuntu:${trimspace(var.ssh_public_key)}"
}

resource "yandex_compute_instance" "probe" {
  name        = "${var.name}-probe"
  platform_id = "standard-v3"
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
    subnet_id          = yandex_vpc_subnet.public.id
    nat                = true
    security_group_ids = [yandex_vpc_security_group.probe.id]
  }
  metadata = { ssh-keys = local.ssh_metadata }
}

resource "yandex_compute_instance" "web" {
  count              = 2
  name               = "${var.name}-web-${count.index + 1}"
  platform_id        = "standard-v3"
  service_account_id = yandex_iam_service_account.web.id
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
    subnet_id          = yandex_vpc_subnet.private.id
    nat                = false
    security_group_ids = [yandex_vpc_security_group.web.id]
  }
  metadata = {
    ssh-keys = local.ssh_metadata
    user-data = "#cloud-config\n${yamlencode({
      write_files = [
        { path = "/opt/hw4/web.py", content = file("${path.module}/app/web.py") },
        { path = "/opt/hw4/metadata.py", content = file("${path.module}/app/metadata.py") },
        { path = "/etc/systemd/system/hw4-web.service", content = <<-UNIT
          [Unit]
          Description=HW4 HTTP backend
          After=network-online.target
          Wants=network-online.target
          [Service]
          User=nobody
          Environment=FUNCTION_ID=${yandex_function.tasks.id}
          ExecStart=/usr/bin/python3 /opt/hw4/web.py
          Restart=on-failure
          [Install]
          WantedBy=multi-user.target
        UNIT
        }
      ]
      runcmd = [["systemctl", "enable", "--now", "hw4-web"]]
    })}"
  }
}

resource "yandex_alb_target_group" "web" {
  name = "${var.name}-web"
  dynamic "target" {
    for_each = yandex_compute_instance.web
    content {
      subnet_id  = yandex_vpc_subnet.private.id
      ip_address = target.value.network_interface[0].ip_address
    }
  }
}

resource "yandex_alb_backend_group" "web" {
  name = "${var.name}-web"
  http_backend {
    name             = "web"
    port             = 8080
    weight           = 1
    target_group_ids = [yandex_alb_target_group.web.id]
    load_balancing_config {
      mode            = "ROUND_ROBIN"
      panic_threshold = 0
    }
    healthcheck {
      timeout             = "2s"
      interval            = "5s"
      healthy_threshold   = 2
      unhealthy_threshold = 2
      http_healthcheck {
        path = "/health"
      }
    }
  }
}

resource "yandex_alb_http_router" "lab" {
  name = var.name
}

resource "yandex_alb_virtual_host" "lab" {
  name           = var.name
  http_router_id = yandex_alb_http_router.lab.id
  route {
    name = "web"
    http_route {
      http_route_action {
        backend_group_id = yandex_alb_backend_group.web.id
        timeout          = "30s"
      }
    }
  }
}

resource "yandex_alb_load_balancer" "lab" {
  name               = var.name
  network_id         = yandex_vpc_network.lab.id
  security_group_ids = [yandex_vpc_security_group.alb.id]
  allocation_policy {
    location {
      zone_id   = var.zone
      subnet_id = yandex_vpc_subnet.public.id
    }
  }
  listener {
    name = "http"
    endpoint {
      address {
        external_ipv4_address {}
      }
      ports = [80]
    }
    http {
      handler {
        http_router_id = yandex_alb_http_router.lab.id
      }
    }
  }
}

output "url" {
  value = "http://${yandex_alb_load_balancer.lab.listener[0].endpoint[0].address[0].external_ipv4_address[0].address}"
}

output "probe_ip" {
  value = yandex_compute_instance.probe.network_interface[0].nat_ip_address
}

output "web_ips" {
  value = yandex_compute_instance.web[*].network_interface[0].ip_address
}

output "alb_id" {
  value = yandex_alb_load_balancer.lab.id
}

output "target_group_id" {
  value = yandex_alb_target_group.web.id
}
