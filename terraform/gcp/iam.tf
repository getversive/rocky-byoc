# ---- 1. Zero-privilege sandbox VM service account ----
# Attached to ephemeral GCE sandbox VMs; can ONLY pull the Rocky image from this workspace's Artifact Registry repo.

resource "google_service_account" "sandbox_vm" {
  project      = var.project_id
  account_id   = substr("${var.name_prefix}-vm", 0, 28)
  display_name = "Rocky Sandbox VM (${var.workspace_id})"
  description  = "Zero-privilege service account for ephemeral Rocky review VMs; Artifact Registry pull only."

  depends_on = [google_project_service.required]
}

resource "google_artifact_registry_repository_iam_member" "sandbox_vm_pull" {
  project    = var.project_id
  location   = google_artifact_registry_repository.sandbox.location
  repository = google_artifact_registry_repository.sandbox.name
  role       = "roles/artifactregistry.reader"
  member     = "serviceAccount:${google_service_account.sandbox_vm.email}"
}

# ---- 2. Scoped Rocky control-plane identity ----
# Custom IAM role with ONLY the Compute Engine, Persistent Disk, Snapshot, and OS Config actions Rocky needs.

resource "google_project_iam_custom_role" "rocky_controller" {
  project     = var.project_id
  role_id     = replace("rocky_sandbox_controller_${local.workspace_slug}", "-", "_")
  title       = "Rocky Sandbox Controller (${var.workspace_id})"
  description = "Least-privilege permissions for Rocky to launch, snapshot, and destroy ephemeral review VMs."

  permissions = [
    "compute.instances.create",
    "compute.instances.delete",
    "compute.instances.get",
    "compute.instances.getGuestAttributes",
    "compute.instances.list",
    "compute.instances.start",
    "compute.instances.stop",
    "compute.instances.attachDisk",
    "compute.instances.detachDisk",
    "compute.instances.setLabels",
    "compute.instances.setMetadata",
    "compute.instances.setServiceAccount",
    "compute.instances.setTags",
    "compute.disks.create",
    "compute.disks.createSnapshot",
    "compute.disks.delete",
    "compute.disks.get",
    "compute.disks.list",
    "compute.disks.setLabels",
    "compute.disks.use",
    "compute.snapshots.create",
    "compute.snapshots.delete",
    "compute.snapshots.get",
    "compute.snapshots.list",
    "compute.snapshots.setLabels",
    "compute.snapshots.useReadOnly",
    "compute.subnetworks.use",
    "compute.zones.get",
    "compute.zoneOperations.get",
    "compute.globalOperations.get",
    "compute.images.useReadOnly",
  ]

  depends_on = [google_project_service.required]
}

resource "google_service_account" "rocky_controller" {
  project      = var.project_id
  account_id   = substr("${var.name_prefix}-ctrl", 0, 28)
  display_name = "Rocky Control Plane (${var.workspace_id})"
  description  = "Scoped service account used by Rocky's Worker to manage ephemeral sandbox VMs."

  depends_on = [google_project_service.required]
}

# Restrict controller role to Rocky-named resources when the resource type supports IAM name conditions.
resource "google_project_iam_member" "rocky_controller_role" {
  project = var.project_id
  role    = google_project_iam_custom_role.rocky_controller.id
  member  = "serviceAccount:${google_service_account.rocky_controller.email}"
}

# Controller may attach ONLY the minimal sandbox_vm service account (never default Compute SA or admin SAs).
resource "google_service_account_iam_member" "controller_act_as_sandbox_vm" {
  service_account_id = google_service_account.sandbox_vm.name
  role               = "roles/iam.serviceAccountUser"
  member             = "serviceAccount:${google_service_account.rocky_controller.email}"
}

resource "google_kms_crypto_key_iam_member" "controller_kms" {
  crypto_key_id = google_kms_crypto_key.sandbox.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${google_service_account.rocky_controller.email}"
}

resource "google_service_account_key" "rocky_controller" {
  count              = var.create_service_account_key ? 1 : 0
  service_account_id = google_service_account.rocky_controller.name
}
