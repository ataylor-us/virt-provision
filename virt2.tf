# VMs on virt2, same options as local.vms in main.tf
locals {
  virt2_vms = {
    spaces = { vcpu = 2, memory_mib = 10240, disk_gib = 32, bridge = "br9", autostart = true }
  }
}

resource "libvirt_volume" "virt2_debian_base" {
  provider = libvirt.virt2

  name = "debian-13-base.qcow2"
  pool = "default"
  target = {
    format = {
      type = "qcow2"
    }
  }
  create = {
    content = {
      url = "https://cloud.debian.org/images/cloud/trixie/latest/debian-13-genericcloud-amd64.qcow2"
    }
  }
}

resource "libvirt_volume" "virt2_disk" {
  for_each = { for k, v in local.virt2_vms : k => v if !try(v.existing, false) }
  provider = libvirt.virt2

  name = "${each.key}.qcow2"
  pool = try(each.value.pool, "default")
  target = {
    format = {
      type = "qcow2"
    }
  }
  capacity = each.value.disk_gib * 1024 * 1024 * 1024

  backing_store = {
    path = libvirt_volume.virt2_debian_base.path
    format = {
      type = "qcow2"
    }
  }
}

resource "libvirt_cloudinit_disk" "virt2_seed" {
  for_each = local.virt2_vms
  provider = libvirt.virt2

  name = "${each.key}-cloudinit"

  user_data = <<-EOF
    #cloud-config
    users:
      - name: alex
        sudo: ALL=(ALL) ALL
        shell: /bin/bash
        passwd: ${var.vm_password_hash}
        lock_passwd: false
        ssh_authorized_keys:
          - ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIFKo4XAoO9Z4jjpOndjKMQAtR8IRQHbn7m1WaI53Ynho
    ssh_pwauth: false
    ssh_deletekeys: false
    timezone: America/New_York
  EOF

  meta_data = <<-EOF
    instance-id: ${each.key}-001
    local-hostname: ${each.key}
  EOF
}

resource "libvirt_volume" "virt2_seed" {
  for_each = local.virt2_vms
  provider = libvirt.virt2

  name = "${each.key}-cloudinit.iso"
  pool = try(each.value.pool, "default")

  create = {
    content = {
      url = libvirt_cloudinit_disk.virt2_seed[each.key].path
    }
  }

  lifecycle {
    ignore_changes = [create]
  }
}

resource "libvirt_domain" "virt2_vm" {
  for_each = local.virt2_vms
  provider = libvirt.virt2

  name        = each.key
  memory      = each.value.memory_mib
  memory_unit = "MiB"
  vcpu        = each.value.vcpu
  type        = "kvm"
  autostart   = try(each.value.autostart, false)

  cpu = {
    mode = "host-passthrough"
  }

  os = {
    type         = "hvm"
    type_arch    = "x86_64"
    type_machine = "q35"
  }

  features = {
    acpi = true
    apic = {}
  }

  devices = {
    disks = [
      {
        source = {
          file = {
            file = try(each.value.existing, false) ? "/var/lib/libvirt/images/${each.key}.qcow2" : libvirt_volume.virt2_disk[each.key].path
          }
        }
        target = {
          dev = "vda"
          bus = "virtio"
        }
        driver = {
          type    = "qcow2"
          discard = "unmap"
        }
      },
      {
        device = "cdrom"
        source = {
          file = {
            file = libvirt_volume.virt2_seed[each.key].path
          }
        }
        target = {
          dev = "sda"
          bus = "sata"
        }
      }
    ]

    interfaces = [
      {
        model = { type = "virtio" }
        mac   = { address = var.mac_addresses[each.key] }
        source = {
          bridge = {
            bridge = try(each.value.bridge, "br0")
          }
        }
      }
    ]

    consoles = [
      {
        target = { type = "serial", port = 0 }
      }
    ]

    channels = [
      {
        source = { unix = { mode = "bind" } }
        target = { virt_io = { name = "org.qemu.guest_agent.0" } }
      }
    ]

    graphics = [
      {
        vnc = {
          auto_port = true
          listen    = "127.0.0.1"
        }
      }
    ]

    rngs = [
      {
        model   = "virtio"
        backend = { random = "/dev/urandom" }
      }
    ]

    mem_balloon = {
      model               = "virtio"
      free_page_reporting = "on"
    }
  }

  running = true
}
