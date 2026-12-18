data "google_project" "current" {
  project_id = var.project_id
}

resource "google_kms_key_ring" "sandbox" {
  project  = var.project_id
  name     = "${var.name_prefix}-${local.workspace_slug}"
  location = var.region

  depends_on = [google_project_service.required]
}

resource "google_kms_crypto_key" "sandbox" {
  name            = "disk-and-image-key"
  key_ring        = google_kms_key_ring.sandbox.id
  rotation_period = "7776000s" # 90 days

  labels = local.common_labels
}

# Allow Compute Engine service agent to encrypt/decrypt golden Persistent Disks and snapshots with this CMEK.
resource "google_kms_crypto_key_iam_member" "compute_service_agent" {
  crypto_key_id = google_kms_crypto_key.sandbox.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:service-${data.google_project.current.number}@compute-system.iam.gserviceaccount.com"
}

resource "google_project_service_identity" "registry" {
  provider = google-beta
  project  = var.project_id
  service  = google_project_service.required["artifactregistry.googleapis.com"].service
}

resource "google_kms_crypto_key_iam_member" "registry_service_agent" {
  crypto_key_id = google_kms_crypto_key.sandbox.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${google_project_service_identity.registry.email}"
}

resource "google_artifact_registry_repository" "sandbox" {
  depends_on    = [google_kms_crypto_key_iam_member.registry_service_agent]
  project       = var.project_id
  location      = var.region
  repository_id = "${var.name_prefix}-${local.workspace_slug}"
  description   = "Rocky BYOC sandbox container images (${var.workspace_id})"
  format        = "DOCKER"
  kms_key_name  = google_kms_crypto_key.sandbox.id
  labels        = local.common_labels

  cleanup_policies {
    id     = "delete-old-untagged"
    action = "DELETE"
    condition {
      tag_state  = "UNTAGGED"
      older_than = "604800s" # 7 days
    }
  }
}
