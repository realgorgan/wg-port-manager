# WireGuard Port Manager

Comprehensive port forwarding management for WireGuard clients behind CGNAT.

## Features

- Simple CLI for adding/removing port forwards
- TCP, UDP, or both protocols
- Persistent across reboots (systemd + database)
- Automatic iptables management
- Status monitoring and logging

## Installation

One-line install (downloads and runs automatically):

```bash
curl -fsSL https://github.com/realgorgan/wg-port-manager/raw/refs/heads/main/install.sh | sudo bash
```

The installer auto-detects your WireGuard and external interfaces, installs dependencies, and sets up the systemd service.

## Usage

```bash
# Add port forwarding
wg-port-manager add <external_port> <internal_ip> <internal_port> [tcp|udp|both] [description]

# Remove port forwarding
wg-port-manager remove <external_port>

# List all rules
wg-port-manager list

# Show detailed status
wg-port-manager status [external_port]

# Restore rules (auto-runs on boot)
wg-port-manager restore

# Remove all rules
wg-port-manager flush

# Export to JSON
wg-port-manager export [output_file]
```

## Examples

```bash
# Web server
sudo wg-port-manager add 8080 10.7.0.2 80 tcp "Web Server"

# Minecraft server (TCP + UDP)
sudo wg-port-manager add 25565 10.7.0.3 25565 both "Minecraft"

# SSH access
sudo wg-port-manager add 2222 10.7.0.4 22 tcp "SSH"

# List all
sudo wg-port-manager list

# Remove port
sudo wg-port-manager remove 8080
```

## How It Works

Manages these iptables rules automatically:

```bash
# Base WireGuard rules (applied once)
iptables -t nat -A POSTROUTING -o eth0 -j MASQUERADE
iptables -A FORWARD -i wg0 -o eth0 -j ACCEPT
iptables -A FORWARD -i eth0 -o wg0 -m state --state RELATED,ESTABLISHED -j ACCEPT

# Per-port rules (for each forwarded port)
iptables -t nat -A PREROUTING -i eth0 -p tcp --dport 3000 -j DNAT --to-destination 10.7.0.2:3000
iptables -A FORWARD -p tcp -d 10.7.0.2 --dport 3000 -j ACCEPT
```

## Configuration

**Files:**
- Database: `/etc/wireguard-port-manager/ports.db`
- Rules Script: `/etc/wireguard-port-manager/iptables-rules.sh`
- Log: `/var/log/wg-port-manager.log`

**Environment Variables:**
```bash
export WG_INTERFACE=wg0           # Default WireGuard interface
export EXTERNAL_INTERFACE=eth0    # Default external interface
```

## Troubleshooting

**Rules not working after reboot:**
```bash
sudo systemctl status wg-port-manager
sudo wg-port-manager restore
```

**Port not forwarding:**
```bash
# Check rule exists
sudo wg-port-manager status <port>

# Verify iptables
sudo iptables -t nat -L PREROUTING -n -v | grep <port>

# Check IP forwarding is enabled
cat /proc/sys/net/ipv4/ip_forward  # Should be 1
```

**View logs:**
```bash
sudo tail -f /var/log/wg-port-manager.log
sudo journalctl -u wg-port-manager -f
```

## Uninstall

```bash
sudo wg-port-manager flush
sudo systemctl disable wg-port-manager
sudo rm /usr/local/bin/wg-port-manager
sudo rm -rf /etc/wireguard-port-manager
sudo rm /etc/systemd/system/wg-port-manager.service
```

## License

MIT
