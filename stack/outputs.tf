output "demo_vm_id" {
  description = "Proxmox VM ID of the Workforce-AI-Security demo VM. Rebuild per POV with: tofu apply -replace='proxmox_virtual_environment_vm.demo'."
  value       = proxmox_virtual_environment_vm.demo.vm_id
}

output "demo_vm_node" {
  description = "Proxmox cluster node hosting the demo VM."
  value       = proxmox_virtual_environment_vm.demo.node_name
}

output "demo_vm_name" {
  description = "VM / Tailscale hostname of the demo VM (RDP to <name>.<tailnet_domain> over the tailnet once joined)."
  value       = proxmox_virtual_environment_vm.demo.name
}
