# WireGuard Port Manager

A comprehensive port forwarding management tool for WireGuard, designed specifically for clients behind CGNAT (Carrier-Grade NAT). This tool simplifies the management of port forwarding rules, provides persistence across reboots, and integrates seamlessly with WireGuard on Ubuntu systems.

## Features

- **Easy Port Management**: Simple CLI commands to add, remove, and list port forwarding rules
- **Protocol Support**: TCP, UDP, or both protocols per rule
- **Persistent Rules**: Automatic restoration of port forwarding rules after system reboot
- **iptables Integration**: Automatically manages iptables NAT and FORWARD rules
- **Status Monitoring**: Detailed status information for each port forwarding rule
- **Database Tracking**: SQLite-like flat file database for rule persistence
- **Systemd Integration**: Auto-start service to restore rules on boot
- **Export/Import**: JSON export for backup and migration
- **Bash Completion**: Tab completion for commands and port numbers
- **Comprehensive Logging**: Activity logging for troubleshooting

## Architecture

The tool manages port forwarding by:

1. **NAT Translation** (PREROUTING chain): Translates incoming traffic on the external port to the WireGuard client's internal IP and port
2. **Forward Rules** (FORWARD chain): Allows the translated traffic to reach the WireGuard client
3. **Masquerading** (POSTROUTING chain): Enables WireGuard clients to access the internet
4. **Stateful Tracking**: Allows established connections to return to clients

### iptables Rules Applied

For each port forwarding rule, the following iptables rules are created:

```bash
# DNAT: Redirect incoming traffic to WireGuard client
iptables -t nat -A PREROUTING -i eth0 -p tcp --dport <external_port> -j DNAT --to-destination <internal_ip>:<internal_port>

# FORWARD: Allow traffic to reach the destination
iptables -A FORWARD -p tcp -d <internal_ip> --dport <internal_port> -j ACCEPT
```

Base WireGuard rules (applied once):

```bash
# NAT for WireGuard clients to access internet
iptables -t nat -A POSTROUTING -o eth0 -j MASQUERADE

# Allow WireGuard clients to forward traffic out
iptables -A FORWARD -i wg0 -o eth0 -j ACCEPT

# Allow established connections back to WireGuard clients
iptables -A FORWARD -i eth0 -o wg0 -m state --state RELATED,ESTABLISHED -j ACCEPT
```

## Installation

### Prerequisites

- Ubuntu 20.04 or later (tested on Ubuntu)
- WireGuard installed and configured
- Root access
- iptables
- systemd (for auto-restore on boot)

### Quick Install

1. Download the installation script and main script:

```bash
wget https://raw.githubusercontent.com/yourusername/wg-port-manager/main/wg-port-manager.sh
wget https://raw.githubusercontent.com/yourusername/wg-port-manager/main/install.sh
chmod +x install.sh wg-port-manager.sh
```

2. Run the installation script:

```bash
sudo ./install.sh
```

The installer will:
- Detect your WireGuard interface automatically
- Detect your external network interface
- Install dependencies (iptables, wireguard-tools)
- Copy the script to `/usr/local/bin/wg-port-manager`
- Enable IP forwarding in sysctl
- Set up base WireGuard forwarding rules
- Install systemd service for auto-restore
- Install bash completion
- Configure iptables-persistent for rule persistence

### Manual Installation

If you prefer manual installation:

```bash
# Copy script
sudo cp wg-port-manager.sh /usr/local/bin/wg-port-manager
sudo chmod +x /usr/local/bin/wg-port-manager

# Create configuration directory
sudo mkdir -p /etc/wireguard-port-manager

# Enable IP forwarding
echo "net.ipv4.ip_forward=1" | sudo tee -a /etc/sysctl.conf
sudo sysctl -p

# Install systemd service
sudo wg-port-manager install
```

## Usage

### Basic Commands

```bash
# Add port forwarding rule
wg-port-manager add <external_port> <internal_ip> <internal_port> [protocol] [description]

# Remove port forwarding rule
wg-port-manager remove <external_port>

# List all port forwarding rules
wg-port-manager list

# Show detailed status
wg-port-manager status [external_port]

# Restore all rules (e.g., after reboot)
wg-port-manager restore

# Remove all port forwarding rules
wg-port-manager flush

# Export rules to JSON
wg-port-manager export [output_file]

# Install systemd service
wg-port-manager install

# Show help
wg-port-manager help
```

### Examples

#### Example 1: Forward Web Server (TCP)

Forward external port 8080 to a web server running on WireGuard client at 10.7.0.2:80:

```bash
sudo wg-port-manager add 8080 10.7.0.2 80 tcp "Web Server"
```

#### Example 2: Forward SSH (TCP)

Forward external port 2222 to SSH on client 10.7.0.3:22:

```bash
sudo wg-port-manager add 2222 10.7.0.3 22 tcp "SSH Access"
```

#### Example 3: Forward Minecraft Server (TCP + UDP)

Minecraft servers need both TCP and UDP:

```bash
sudo wg-port-manager add 25565 10.7.0.4 25565 both "Minecraft Server"
```

#### Example 4: Forward Multiple Services

```bash
# Web server
sudo wg-port-manager add 8080 10.7.0.2 80 tcp "HTTP"
sudo wg-port-manager add 8443 10.7.0.2 443 tcp "HTTPS"

# Game server
sudo wg-port-manager add 27015 10.7.0.5 27015 both "CS:GO Server"

# VoIP server
sudo wg-port-manager add 3478 10.7.0.6 3478 udp "STUN/TURN"
```

#### Example 5: List and Manage Rules

```bash
# List all rules
sudo wg-port-manager list

# Check specific port status
sudo wg-port-manager status 8080

# Remove a rule
sudo wg-port-manager remove 8080

# Remove all rules
sudo wg-port-manager flush
```

#### Example 6: Backup and Restore

```bash
# Export rules to backup file
sudo wg-port-manager export /backup/wg-ports-$(date +%Y%m%d).json

# After system reinstall or migration, restore by re-adding rules
# (Import feature can be added if needed)
```

## Configuration

### Environment Variables

You can customize the behavior using environment variables:

```bash
# Set custom WireGuard interface (default: wg0)
export WG_INTERFACE=wg1

# Set custom external interface (default: eth0)
export EXTERNAL_INTERFACE=ens3

# Run command with custom settings
sudo WG_INTERFACE=wg1 EXTERNAL_INTERFACE=ens3 wg-port-manager add 3000 10.7.0.2 3000
```

### Configuration Files

- **Database**: `/etc/wireguard-port-manager/ports.db` - Stores all port forwarding rules
- **iptables Script**: `/etc/wireguard-port-manager/iptables-rules.sh` - Auto-generated script for rule restoration
- **Log File**: `/var/log/wg-port-manager.log` - Activity log
- **Environment Config**: `/etc/default/wg-port-manager` - Default interface settings

### Database Format

The ports database is a colon-separated flat file:

```
<external_port>:<internal_ip>:<internal_port>:<protocol>:<description>:<timestamp>
```

Example:

```
3000:10.7.0.2:3000:tcp:Web Server:1678901234
8080:10.7.0.3:80:tcp:HTTP:1678901245
25565:10.7.0.4:25565:both:Minecraft:1678901256
```

## Systemd Service

The systemd service ensures port forwarding rules are restored automatically after reboot.

### Service Management

```bash
# Check service status
sudo systemctl status wg-port-manager

# Start service (restore rules)
sudo systemctl start wg-port-manager

# Stop service (does not remove rules)
sudo systemctl stop wg-port-manager

# Enable auto-start on boot
sudo systemctl enable wg-port-manager

# Disable auto-start
sudo systemctl disable wg-port-manager

# View service logs
sudo journalctl -u wg-port-manager
```

### Service File Location

`/etc/systemd/system/wg-port-manager.service`

The service runs after WireGuard starts and executes the iptables rules script.

## Persistence

Port forwarding rules are persisted through multiple mechanisms:

1. **Database**: All rules stored in `/etc/wireguard-port-manager/ports.db`
2. **iptables Script**: Auto-generated restoration script at `/etc/wireguard-port-manager/iptables-rules.sh`
3. **Systemd Service**: Automatically restores rules on boot
4. **iptables-persistent**: Optional integration for additional persistence

### How Persistence Works

1. When you add a rule, it's saved to the database
2. The iptables restoration script is regenerated
3. On reboot, systemd runs the restoration script
4. All rules are re-applied to iptables

## Troubleshooting

### Rules Not Working After Reboot

```bash
# Manually restore rules
sudo wg-port-manager restore

# Check systemd service status
sudo systemctl status wg-port-manager

# Check if service is enabled
sudo systemctl is-enabled wg-port-manager

# Enable if not enabled
sudo systemctl enable wg-port-manager
```

### Port Not Forwarding

```bash
# Check if rule exists
sudo wg-port-manager status <port>

# Verify iptables rules
sudo iptables -t nat -L PREROUTING -n -v | grep <port>
sudo iptables -L FORWARD -n -v | grep <internal_ip>

# Check IP forwarding is enabled
cat /proc/sys/net/ipv4/ip_forward  # Should output: 1

# Enable if disabled
sudo sysctl -w net.ipv4.ip_forward=1
```

### Client Cannot Connect

```bash
# Verify WireGuard is running
sudo wg show

# Check client is connected and has correct IP
sudo wg show wg0

# Verify client's internal IP matches your rule
sudo wg-port-manager list

# Test connectivity from server
ping <internal_ip>

# Check if client's service is running
# (SSH into client via WireGuard and verify)
```

### View Logs

```bash
# View port manager logs
sudo tail -f /var/log/wg-port-manager.log

# View systemd service logs
sudo journalctl -u wg-port-manager -f

# View iptables logs (if enabled)
sudo tail -f /var/log/kern.log | grep iptables
```

### Debugging iptables Rules

```bash
# List all NAT rules
sudo iptables -t nat -L -n -v

# List all FORWARD rules
sudo iptables -L FORWARD -n -v

# Watch iptables counters in real-time
watch -n 1 'sudo iptables -t nat -L -n -v'

# Enable iptables logging for debugging
sudo iptables -t nat -I PREROUTING -p tcp --dport <port> -j LOG --log-prefix "PREROUTING: "
sudo iptables -I FORWARD -d <internal_ip> -j LOG --log-prefix "FORWARD: "
```

## Security Considerations

### Best Practices

1. **Firewall on Clients**: Always run a firewall on WireGuard clients
2. **Minimize Exposed Ports**: Only forward necessary ports
3. **Use Strong Authentication**: Ensure services use strong passwords/keys
4. **Regular Audits**: Periodically review forwarding rules with `wg-port-manager list`
5. **Rate Limiting**: Consider adding iptables rate limiting for exposed services:

```bash
# Example: Rate limit SSH attempts
sudo iptables -A FORWARD -p tcp -d 10.7.0.2 --dport 22 \
    -m state --state NEW -m recent --set --name SSH
sudo iptables -A FORWARD -p tcp -d 10.7.0.2 --dport 22 \
    -m state --state NEW -m recent --update --seconds 60 --hitcount 4 --name SSH -j DROP
```

### Access Control

Restrict port forwarding to specific source IPs:

```bash
# Modify the add_port function or manually add:
sudo iptables -I FORWARD -p tcp -d <internal_ip> --dport <port> \
    -s <trusted_ip> -j ACCEPT
sudo iptables -A FORWARD -p tcp -d <internal_ip> --dport <port> -j DROP
```

## Advanced Usage

### Custom Interface Names

If using non-standard interface names:

```bash
# Set interfaces via environment variables
export WG_INTERFACE=wg-cgnat
export EXTERNAL_INTERFACE=ens18

sudo wg-port-manager add 3000 10.7.0.2 3000 tcp "Web Server"
```

### Batch Operations

Add multiple rules using a script:

```bash
#!/bin/bash

# Define your port forwarding rules
RULES=(
    "8080 10.7.0.2 80 tcp Web-Server"
    "8443 10.7.0.2 443 tcp HTTPS"
    "2222 10.7.0.3 22 tcp SSH"
    "25565 10.7.0.4 25565 both Minecraft"
)

# Add each rule
for rule in "${RULES[@]}"; do
    sudo wg-port-manager add $rule
done
```

### Integration with WireGuard Client Management

Automatically remove port forwards when removing a WireGuard peer:

```bash
#!/bin/bash
# remove-peer.sh

PEER_IP=$1

# Remove all port forwards for this peer
for port in $(grep ":${PEER_IP}:" /etc/wireguard-port-manager/ports.db | cut -d: -f1); do
    sudo wg-port-manager remove "$port"
done

# Remove WireGuard peer
sudo wg set wg0 peer <public_key> remove
```

### Monitoring with Netdata or Prometheus

Export port forwarding statistics:

```bash
# Get statistics for specific port
sudo iptables -t nat -L PREROUTING -n -v -x | grep "dpt:3000"
```

## Uninstallation

To completely remove the port manager:

```bash
# Remove all forwarding rules
sudo wg-port-manager flush

# Disable and remove systemd service
sudo systemctl disable wg-port-manager
sudo systemctl stop wg-port-manager
sudo rm /etc/systemd/system/wg-port-manager.service
sudo systemctl daemon-reload

# Remove configuration and data
sudo rm -rf /etc/wireguard-port-manager
sudo rm /var/log/wg-port-manager.log

# Remove script
sudo rm /usr/local/bin/wg-port-manager

# Remove bash completion
sudo rm /etc/bash_completion.d/wg-port-manager

# Remove environment config
sudo rm /etc/default/wg-port-manager
```

## FAQ

**Q: Can I use this with multiple WireGuard interfaces?**

A: Yes, set the `WG_INTERFACE` environment variable when running commands, or modify `/etc/default/wg-port-manager`.

**Q: Do I need to restart WireGuard when adding port forwards?**

A: No, port forwarding rules are independent of WireGuard and take effect immediately.

**Q: Can I forward the same external port to multiple internal IPs?**

A: No, each external port can only forward to one destination. You'll need different external ports for different services.

**Q: What happens if my WireGuard client's IP changes?**

A: You'll need to remove the old rule and add a new one with the updated IP. Consider using static IPs in WireGuard configuration.

**Q: Can I forward port ranges?**

A: The current version doesn't support port ranges directly. You can add individual ports in a loop or modify the script to support ranges.

**Q: Does this work with IPv6?**

A: The current version is designed for IPv4. IPv6 support could be added by modifying the iptables commands to use ip6tables.

## Contributing

Contributions are welcome! Areas for improvement:

- IPv6 support
- Port range forwarding
- Web UI dashboard
- Import from JSON
- Integration with WireGuard UI tools
- GeoIP-based access control
- Automatic rule cleanup for removed peers

## License

MIT License - feel free to modify and distribute.

## Support

For issues, questions, or feature requests, please open an issue on GitHub.

## Changelog

### Version 1.0.0 (Initial Release)

- Port forwarding management (add, remove, list)
- TCP, UDP, and both protocol support
- Persistent storage with database
- Automatic rule restoration on boot
- Systemd service integration
- iptables-persistent integration
- Status monitoring and detailed information
- JSON export functionality
- Bash completion
- Comprehensive logging
- Installation script with auto-detection

## Credits

Created to simplify port forwarding management for WireGuard users behind CGNAT, inspired by the need for easy-to-use tooling for self-hosted services.
