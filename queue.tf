locals {
  roles = {
    "queue-admin" = ["ymq.admin"]
    "api"         = ["ymq.writer"]
    "worker"      = ["ymq.reader"]
    "group"       = ["compute.editor", "vpc.user", "monitoring.viewer"]
  }
  role_bindings = {
    for pair in flatten([
      for account, roles in local.roles : [
        for role in roles : { account = account, role = role }
      ]
    ]) : "${pair.account}/${pair.role}" => pair
  }
  runtime_env = {
    QUEUE_URL     = yandex_message_queue.tasks.id
    RESULT_BUCKET = yandex_storage_bucket.results.bucket
  }
}

resource "yandex_iam_service_account" "web" {
  name = "${var.name}-web"
}

resource "yandex_iam_service_account" "queue" {
  for_each = local.roles
  name     = "${var.name}-${each.key}"
}

resource "yandex_resourcemanager_folder_iam_member" "queue" {
  for_each  = local.role_bindings
  folder_id = var.folder_id
  role      = each.value.role
  member    = "serviceAccount:${yandex_iam_service_account.queue[each.value.account].id}"
}

resource "yandex_iam_service_account_iam_member" "assign_worker" {
  service_account_id = yandex_iam_service_account.queue["worker"].id
  role               = "iam.serviceAccounts.user"
  member             = "serviceAccount:${yandex_iam_service_account.queue["group"].id}"
}

resource "yandex_iam_service_account_static_access_key" "queue" {
  for_each           = toset(["queue-admin", "api", "worker"])
  service_account_id = yandex_iam_service_account.queue[each.key].id
}

resource "yandex_message_queue" "tasks" {
  name                       = "${var.name}-tasks"
  access_key                 = yandex_iam_service_account_static_access_key.queue["queue-admin"].access_key
  secret_key                 = yandex_iam_service_account_static_access_key.queue["queue-admin"].secret_key
  visibility_timeout_seconds = 60
  message_retention_seconds  = 86400
  depends_on                 = [yandex_resourcemanager_folder_iam_member.queue]
}

resource "yandex_storage_bucket" "results" {
  folder_id     = var.folder_id
  bucket        = "${var.name}-results"
  force_destroy = true
}

resource "yandex_storage_bucket_iam_binding" "runtime" {
  for_each = { api = "storage.viewer", worker = "storage.uploader" }
  bucket   = yandex_storage_bucket.results.bucket
  role     = each.value
  members  = ["serviceAccount:${yandex_iam_service_account.queue[each.key].id}"]
}

resource "yandex_lockbox_secret_iam_member" "runtime" {
  for_each  = yandex_lockbox_secret.runtime
  secret_id = each.value.id
  role      = "lockbox.payloadViewer"
  member    = "serviceAccount:${yandex_iam_service_account.queue[each.key].id}"
}

resource "yandex_lockbox_secret" "runtime" {
  for_each = toset(["api", "worker"])
  name     = "${var.name}-${each.key}"
}

resource "yandex_lockbox_secret_version" "runtime" {
  for_each  = yandex_lockbox_secret.runtime
  secret_id = each.value.id
  entries {
    key        = "AWS_ACCESS_KEY_ID"
    text_value = yandex_iam_service_account_static_access_key.queue[each.key].access_key
  }
  entries {
    key        = "AWS_SECRET_ACCESS_KEY"
    text_value = yandex_iam_service_account_static_access_key.queue[each.key].secret_key
  }
}

data "archive_file" "api" {
  type        = "zip"
  output_path = "${path.module}/function.zip"
  source {
    filename = "handler.py"
    content  = file("${path.module}/function/handler.py")
  }
  source {
    filename = "common.py"
    content  = file("${path.module}/app/common.py")
  }
  source {
    filename = "requirements.txt"
    content  = file("${path.module}/app/requirements.txt")
  }
}

resource "yandex_function" "tasks" {
  name               = "${var.name}-tasks"
  user_hash          = data.archive_file.api.output_sha256
  runtime            = "python312"
  entrypoint         = "handler.handler"
  memory             = "256"
  execution_timeout  = "18"
  service_account_id = yandex_iam_service_account.queue["api"].id
  environment        = local.runtime_env
  content {
    zip_filename = data.archive_file.api.output_path
  }
  dynamic "secrets" {
    for_each = toset(["AWS_ACCESS_KEY_ID", "AWS_SECRET_ACCESS_KEY"])
    content {
      id                   = yandex_lockbox_secret.runtime["api"].id
      version_id           = yandex_lockbox_secret_version.runtime["api"].id
      key                  = secrets.key
      environment_variable = secrets.key
    }
  }
  depends_on = [
    yandex_resourcemanager_folder_iam_member.queue,
    yandex_lockbox_secret_iam_member.runtime,
    yandex_storage_bucket_iam_binding.runtime,
  ]
}

resource "yandex_function_iam_binding" "web" {
  function_id = yandex_function.tasks.id
  role        = "functions.functionInvoker"
  members     = ["serviceAccount:${yandex_iam_service_account.web.id}"]
}

output "queue_name" {
  value = yandex_message_queue.tasks.name
}

output "function_id" {
  value = yandex_function.tasks.id
}
