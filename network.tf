resource "yandex_vpc_network" "lab" {
  name = var.name
}

resource "yandex_vpc_subnet" "public" {
  name           = "${var.name}-public"
  zone           = var.zone
  network_id     = yandex_vpc_network.lab.id
  v4_cidr_blocks = ["10.40.1.0/24"]
}

resource "yandex_vpc_gateway" "nat" {
  name = "${var.name}-nat"
  shared_egress_gateway {}
}

resource "yandex_vpc_route_table" "private" {
  name       = "${var.name}-private"
  network_id = yandex_vpc_network.lab.id
  static_route {
    destination_prefix = "0.0.0.0/0"
    gateway_id         = yandex_vpc_gateway.nat.id
  }
}

resource "yandex_vpc_subnet" "private" {
  name           = "${var.name}-private"
  zone           = var.zone
  network_id     = yandex_vpc_network.lab.id
  route_table_id = yandex_vpc_route_table.private.id
  v4_cidr_blocks = ["10.40.2.0/24"]
}

resource "yandex_vpc_security_group" "probe" {
  name       = "${var.name}-probe"
  network_id = yandex_vpc_network.lab.id
  ingress {
    protocol       = "TCP"
    port           = 22
    v4_cidr_blocks = [var.admin_cidr]
  }
  egress {
    protocol       = "ANY"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "yandex_vpc_security_group" "alb" {
  name       = "${var.name}-alb"
  network_id = yandex_vpc_network.lab.id
  ingress {
    protocol       = "TCP"
    port           = 80
    v4_cidr_blocks = [var.admin_cidr]
  }
  ingress {
    protocol          = "TCP"
    port              = 30080
    predefined_target = "loadbalancer_healthchecks"
  }
  egress {
    protocol       = "TCP"
    port           = 8080
    v4_cidr_blocks = yandex_vpc_subnet.private.v4_cidr_blocks
  }
}

resource "yandex_vpc_security_group" "web" {
  name       = "${var.name}-web"
  network_id = yandex_vpc_network.lab.id
  ingress {
    protocol          = "TCP"
    port              = 8080
    security_group_id = yandex_vpc_security_group.alb.id
  }
  ingress {
    protocol          = "TCP"
    port              = 22
    security_group_id = yandex_vpc_security_group.probe.id
  }
  egress {
    protocol       = "ANY"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "yandex_vpc_security_group" "worker" {
  name       = "${var.name}-worker"
  network_id = yandex_vpc_network.lab.id
  ingress {
    protocol          = "TCP"
    port              = 22
    security_group_id = yandex_vpc_security_group.probe.id
  }
  egress {
    protocol       = "ANY"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}
