output "rocky_provider_config" {
  description = "Pasteable configuration object for Rocky Settings -> Sandboxes (Google Cloud BYOC provider)."
  value = {
    provider       = "gcp"
    schema_version = 1
    workspace_id   = var.workspace_id
    project_id     = var.project_id
    region         = var.region
    zone           = var.zone
    network = {
      vpc_self_link    = google_compute_network.sandbox.self_link
      subnet_self_link = google_compute_subnetwork.sandbox.self_link
      network_tag      = local.sandbox_network_tag
    }
    compute = {
      default_machine_type    = var.default_machine_type
      vm_service_account      = google_service_account.sandbox_vm.email
      base_image_family       = "projects/ubuntu-os-cloud/global/images/family/ubuntu-2404-lts-amd64"
      exec_transport          = "runner_control_channel"
      data_device             = "/dev/disk/by-id/google-rocky-data"
      shielded_vm_required    = true
      block_project_ssh_keys  = true
    }
    storage = {
      kms_key_name        = google_kms_crypto_key.sandbox.id
      artifact_repository = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.sandbox.repository_id}"
    }
    identity = {
      controller_service_account = google_service_account.rocky_controller.email
      auth_mode                  = var.create_service_account_key ? "service_account_key" : "workload_identity"
    }
    tags = local.common_labels
  }
}

output "rocky_controller_service_account_key_json" {
  description = "Base64-encoded service account key JSON when create_service_account_key = true. Store only in Rocky Settings -> Sandboxes."
  value       = var.create_service_account_key ? google_service_account_key.rocky_controller[0].private_key : null
  sensitive   = true
}

output "artifact_registry_url" {
  description = "Push the Rocky sandbox image (infra/fly/Dockerfile) to this Artifact Registry path."
  value       = "${var.region}-docker.pkg.dev/${var.project_id}/${google_artifact_registry_repository.sandbox.repository_id}"
}
