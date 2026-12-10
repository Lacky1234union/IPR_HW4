terraform {
  required_version = ">= 1.8"
  required_providers {
    yandex = {
      source  = "yandex-cloud/yandex"
      version = "0.263.0"
    }
    archive = {
      source  = "hashicorp/archive"
      version = "~> 2.7"
    }
  }
}

provider "yandex" {
  folder_id = var.folder_id
  zone      = var.zone
}

variable "folder_id" {
  type = string
}

variable "zone" {
  type    = string
  default = "ru-central1-a"
}

variable "admin_cidr" {
  description = "IPv4 CIDR администратора и клиента демонстрации"
  type        = string
  validation {
    condition     = can(cidrnetmask(var.admin_cidr)) && var.admin_cidr != "0.0.0.0/0"
    error_message = "Укажите ограниченный IPv4 CIDR, например адрес клиента с маской /32."
  }
}

variable "ssh_public_key" {
  type = string
}

variable "name" {
  description = "Уникальный префикс ресурсов, включая имя бакета"
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{4,29}[a-z0-9]$", var.name))
    error_message = "Префикс должен состоять из 6–31 строчной латинской буквы, цифры или дефиса и начинаться с буквы."
  }
}
