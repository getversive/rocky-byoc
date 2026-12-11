locals {
  workspace_slug = lower(replace(var.workspace_id, "_", "-"))
  common_labels = merge(var.labels, {
    "rocky-managed"   = "true"
    "rocky-workspace" = local.workspace_slug
    "managed-by"      = "terraform"
  })
  sandbox_network_tag = "${var.name_prefix}-vm"
}

resource "google_project_service" "required" {
  for_each = toset([
    "compute.googleapis.com",
    "artifactregistry.googleapis.com",
    "cloudkms.googleapis.com",
    "iam.googleapis.com",
    "osconfig.googleapis.com",
  ])

  project            = var.project_id
  service            = each.value
  disable_on_destroy = false
}

resource "google_compute_network" "sandbox" {
  project                 = var.project_id
  name                    = "${var.name_prefix}-vpc"
  auto_create_subnetworks = false
  routing_mode            = "REGIONAL"

  depends_on = [google_project_service.required]
}

resource "google_compute_subnetwork" "sandbox" {
  project                  = var.project_id
  name                     = "${var.name_prefix}-subnet"
  ip_cidr_range            = var.subnet_cidr
  region                   = var.region
  network                  = google_compute_network.sandbox.id
  private_ip_google_access = true
}

resource "google_compute_router" "sandbox" {
  project = var.project_id
  name    = "${var.name_prefix}-router"
  region  = var.region
  network = google_compute_network.sandbox.id
}

resource "google_compute_router_nat" "sandbox" {
  project                            = var.project_id
  name                               = "${var.name_prefix}-nat"
  router                             = google_compute_router.sandbox.name
  region                             = var.region
  nat_ip_allocate_option             = "AUTO_ONLY"
  source_subnetwork_ip_ranges_to_nat = "LIST_OF_SUBNETWORKS"

  subnetwork {
    name                    = google_compute_subnetwork.sandbox.id
    source_ip_ranges_to_nat = ["ALL_IP_RANGES"]
  }
}

# Zero-ingress policy: deny every inbound connection (no SSH, no exposed services).
resource "google_compute_firewall" "deny_all_ingress" {
  project     = var.project_id
  name        = "${var.name_prefix}-deny-all-ingress"
  network     = google_compute_network.sandbox.name
  direction   = "INGRESS"
  priority    = 1000
  target_tags = [local.sandbox_network_tag]

  deny {
    protocol = "all"
  }

  source_ranges = ["0.0.0.0/0"]
}

# Allow outbound HTTPS and HTTP through Cloud NAT; per-host allowlisting is enforced inside each VM.
resource "google_compute_firewall" "allow_web_egress" {
  project     = var.project_id
  name        = "${var.name_prefix}-allow-web-egress"
  network     = google_compute_network.sandbox.name
  direction   = "EGRESS"
  priority    = 900
  target_tags = [local.sandbox_network_tag]

  allow {
    protocol = "tcp"
    ports    = ["443", "80"]
  }

  allow {
    protocol = "udp"
    ports    = ["53"]
  }

  destination_ranges = ["0.0.0.0/0"]
}

# Deny all other egress (blocks arbitrary ports and lateral VPC traffic).
resource "google_compute_firewall" "deny_other_egress" {
  project     = var.project_id
  name        = "${var.name_prefix}-deny-other-egress"
  network     = google_compute_network.sandbox.name
  direction   = "EGRESS"
  priority    = 1000
  target_tags = [local.sandbox_network_tag]

  deny {
    protocol = "all"
  }

  destination_ranges = ["0.0.0.0/0"]
}
