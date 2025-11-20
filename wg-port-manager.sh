#!/bin/bash

#############################################
# WireGuard Port Manager
# Comprehensive port forwarding management for WireGuard clients behind CGNAT
#############################################

set -e

# Configuration
CONFIG_DIR="/etc/wireguard-port-manager"
PORTS_DB="${CONFIG_DIR}/ports.db"
IPTABLES_RULES="${CONFIG_DIR}/iptables-rules.sh"
WG_INTERFACE="${WG_INTERFACE:-wg0}"
EXTERNAL_INTERFACE="${EXTERNAL_INTERFACE:-eth0}"
LOG_FILE="/var/log/wg-port-manager.log"

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Initialize configuration directory
init_config() {
    if [[ ! -d "$CONFIG_DIR" ]]; then
        mkdir -p "$CONFIG_DIR"
        touch "$PORTS_DB"
        touch "$IPTABLES_RULES"
        chmod 600 "$PORTS_DB"
        chmod 700 "$IPTABLES_RULES"
        log "Initialized configuration directory: $CONFIG_DIR"
    fi
}

# Logging function
log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LOG_FILE"
}

# Print colored output
print_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $*"
}

print_error() {
    echo -e "${RED}[ERROR]${NC} $*" >&2
}

print_info() {
    echo -e "${BLUE}[INFO]${NC} $*"
}

print_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $*"
}

# Check if running as root
check_root() {
    if [[ $EUID -ne 0 ]]; then
        print_error "This script must be run as root"
        exit 1
    fi
}

# Validate IP address
validate_ip() {
    local ip=$1
    if [[ $ip =~ ^[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}$ ]]; then
        return 0
    else
        return 1
    fi
}

# Validate port number
validate_port() {
    local port=$1
    if [[ $port =~ ^[0-9]+$ ]] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ]; then
        return 0
    else
        return 1
    fi
}

# Check if port is already forwarded
is_port_used() {
    local port=$1
    grep -q "^${port}:" "$PORTS_DB" 2>/dev/null
}

# Check if external port is in use by system
is_port_listening() {
    local port=$1
    netstat -tuln | grep -q ":${port} " 2>/dev/null || \
    ss -tuln | grep -q ":${port} " 2>/dev/null
}

# Get client IP from WireGuard peer public key or name
get_client_ip() {
    local identifier=$1

    # Check if it's already an IP
    if validate_ip "$identifier"; then
        echo "$identifier"
        return 0
    fi

    # Try to find in WireGuard config
    local wg_conf="/etc/wireguard/${WG_INTERFACE}.conf"
    if [[ -f "$wg_conf" ]]; then
        # Look for AllowedIPs associated with the peer
        local ip=$(awk -v id="$identifier" '
            /^\[Peer\]/ { in_peer=1; peer_match=0; ip="" }
            in_peer && /^#.*Name.*=/ && $0 ~ id { peer_match=1 }
            in_peer && /^PublicKey/ && $0 ~ id { peer_match=1 }
            in_peer && peer_match && /^AllowedIPs/ {
                match($0, /([0-9]+\.[0-9]+\.[0-9]+\.[0-9]+)/, arr)
                if (arr[1]) print arr[1]
            }
        ' "$wg_conf" | head -1)

        if [[ -n "$ip" ]]; then
            echo "$ip"
            return 0
        fi
    fi

    return 1
}

# Add port forwarding rule
add_port() {
    local external_port=$1
    local internal_ip=$2
    local internal_port=$3
    local protocol=${4:-tcp}
    local description=$5

    # Validate inputs
    if ! validate_port "$external_port"; then
        print_error "Invalid external port: $external_port"
        return 1
    fi

    if ! validate_ip "$internal_ip"; then
        print_error "Invalid internal IP: $internal_ip"
        return 1
    fi

    if ! validate_port "$internal_port"; then
        print_error "Invalid internal port: $internal_port"
        return 1
    fi

    if [[ "$protocol" != "tcp" ]] && [[ "$protocol" != "udp" ]] && [[ "$protocol" != "both" ]]; then
        print_error "Protocol must be tcp, udp, or both"
        return 1
    fi

    # Check if port already used
    if is_port_used "$external_port"; then
        print_error "External port $external_port is already forwarded"
        return 1
    fi

    # Check if port is listening on system
    if is_port_listening "$external_port"; then
        print_warning "Port $external_port appears to be in use on this system"
        read -p "Continue anyway? (y/N): " -n 1 -r
        echo
        if [[ ! $REPLY =~ ^[Yy]$ ]]; then
            return 1
        fi
    fi

    # Add iptables rules
    apply_forwarding_rules "$external_port" "$internal_ip" "$internal_port" "$protocol" "add"

    # Save to database
    echo "${external_port}:${internal_ip}:${internal_port}:${protocol}:${description:-N/A}:$(date +%s)" >> "$PORTS_DB"

    # Update persistent rules
    generate_iptables_script

    log "Added port forwarding: ${external_port} -> ${internal_ip}:${internal_port} (${protocol})"
    print_success "Port forwarding added: ${external_port} -> ${internal_ip}:${internal_port} (${protocol})"
}

# Apply iptables forwarding rules
apply_forwarding_rules() {
    local external_port=$1
    local internal_ip=$2
    local internal_port=$3
    local protocol=$4
    local action=$5  # add or delete

    local iptables_action=""
    if [[ "$action" == "add" ]]; then
        iptables_action="-A"
    elif [[ "$action" == "delete" ]]; then
        iptables_action="-D"
    else
        print_error "Invalid iptables action: $action"
        return 1
    fi

    # Function to apply rules for a specific protocol
    apply_protocol_rules() {
        local proto=$1

        # PREROUTING: DNAT incoming traffic to internal IP
        iptables -t nat $iptables_action PREROUTING -i "$EXTERNAL_INTERFACE" \
            -p "$proto" --dport "$external_port" \
            -j DNAT --to-destination "${internal_ip}:${internal_port}" 2>/dev/null || true

        # FORWARD: Allow forwarded traffic to destination
        iptables $iptables_action FORWARD -p "$proto" \
            -d "$internal_ip" --dport "$internal_port" \
            -j ACCEPT 2>/dev/null || true
    }

    # Apply rules based on protocol
    if [[ "$protocol" == "both" ]]; then
        apply_protocol_rules "tcp"
        apply_protocol_rules "udp"
    else
        apply_protocol_rules "$protocol"
    fi
}

# Remove port forwarding rule
remove_port() {
    local external_port=$1

    if ! validate_port "$external_port"; then
        print_error "Invalid port: $external_port"
        return 1
    fi

    # Get rule details from database
    local rule=$(grep "^${external_port}:" "$PORTS_DB" 2>/dev/null)

    if [[ -z "$rule" ]]; then
        print_error "Port $external_port is not being forwarded"
        return 1
    fi

    # Parse rule
    IFS=':' read -r port internal_ip internal_port protocol description timestamp <<< "$rule"

    # Remove iptables rules
    apply_forwarding_rules "$port" "$internal_ip" "$internal_port" "$protocol" "delete"

    # Remove from database
    sed -i "/^${external_port}:/d" "$PORTS_DB"

    # Update persistent rules
    generate_iptables_script

    log "Removed port forwarding: ${external_port} -> ${internal_ip}:${internal_port}"
    print_success "Port forwarding removed: $external_port"
}

# List all port forwarding rules
list_ports() {
    if [[ ! -s "$PORTS_DB" ]]; then
        print_info "No port forwarding rules configured"
        return 0
    fi

    echo -e "\n${BLUE}WireGuard Port Forwarding Rules${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    printf "%-12s %-20s %-10s %-15s %-20s\n" "EXT PORT" "DESTINATION" "PROTOCOL" "DESCRIPTION" "CREATED"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    while IFS=':' read -r port internal_ip internal_port protocol description timestamp; do
        local created=$(date -d "@$timestamp" '+%Y-%m-%d %H:%M' 2>/dev/null || echo "Unknown")
        printf "%-12s %-20s %-10s %-15s %-20s\n" \
            "$port" \
            "${internal_ip}:${internal_port}" \
            "$protocol" \
            "${description:0:15}" \
            "$created"
    done < "$PORTS_DB"

    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo ""
}

# Show detailed status
show_status() {
    local external_port=$1

    if [[ -z "$external_port" ]]; then
        list_ports
        return 0
    fi

    local rule=$(grep "^${external_port}:" "$PORTS_DB" 2>/dev/null)

    if [[ -z "$rule" ]]; then
        print_error "Port $external_port is not being forwarded"
        return 1
    fi

    IFS=':' read -r port internal_ip internal_port protocol description timestamp <<< "$rule"

    echo -e "\n${BLUE}Port Forwarding Details${NC}"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo "External Port:    $port"
    echo "Internal IP:      $internal_ip"
    echo "Internal Port:    $internal_port"
    echo "Protocol:         $protocol"
    echo "Description:      $description"
    echo "Created:          $(date -d "@$timestamp" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo 'Unknown')"
    echo ""
    echo "Active iptables rules:"
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

    # Check NAT rules
    iptables -t nat -L PREROUTING -n -v | grep -E "dpt:${port}.*to:${internal_ip}:${internal_port}" || \
        print_warning "NAT rule not found in iptables"

    # Check FORWARD rules
    iptables -L FORWARD -n -v | grep -E "${internal_ip}.*dpt:${internal_port}" || \
        print_warning "FORWARD rule not found in iptables"

    echo ""
}

# Generate persistent iptables script
generate_iptables_script() {
    cat > "$IPTABLES_RULES" << 'EOF'
#!/bin/bash
# Auto-generated iptables rules for WireGuard port forwarding
# Generated by wg-port-manager

EOF

    echo "# WireGuard interface: $WG_INTERFACE" >> "$IPTABLES_RULES"
    echo "# External interface: $EXTERNAL_INTERFACE" >> "$IPTABLES_RULES"
    echo "" >> "$IPTABLES_RULES"

    # Add base WireGuard forwarding rules
    cat >> "$IPTABLES_RULES" << EOF
# Enable IP forwarding
echo 1 > /proc/sys/net/ipv4/ip_forward

# Base WireGuard NAT and forwarding rules
iptables -t nat -C POSTROUTING -o $EXTERNAL_INTERFACE -j MASQUERADE 2>/dev/null || \\
    iptables -t nat -A POSTROUTING -o $EXTERNAL_INTERFACE -j MASQUERADE

iptables -C FORWARD -i $WG_INTERFACE -o $EXTERNAL_INTERFACE -j ACCEPT 2>/dev/null || \\
    iptables -A FORWARD -i $WG_INTERFACE -o $EXTERNAL_INTERFACE -j ACCEPT

iptables -C FORWARD -i $EXTERNAL_INTERFACE -o $WG_INTERFACE -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || \\
    iptables -A FORWARD -i $EXTERNAL_INTERFACE -o $WG_INTERFACE -m state --state RELATED,ESTABLISHED -j ACCEPT

EOF

    # Add port forwarding rules
    if [[ -s "$PORTS_DB" ]]; then
        echo "# Port forwarding rules" >> "$IPTABLES_RULES"
        while IFS=':' read -r port internal_ip internal_port protocol description timestamp; do
            echo "" >> "$IPTABLES_RULES"
            echo "# ${description} (${port} -> ${internal_ip}:${internal_port})" >> "$IPTABLES_RULES"

            if [[ "$protocol" == "both" ]]; then
                for proto in tcp udp; do
                    cat >> "$IPTABLES_RULES" << EOF
iptables -t nat -C PREROUTING -i $EXTERNAL_INTERFACE -p $proto --dport $port -j DNAT --to-destination ${internal_ip}:${internal_port} 2>/dev/null || \\
    iptables -t nat -A PREROUTING -i $EXTERNAL_INTERFACE -p $proto --dport $port -j DNAT --to-destination ${internal_ip}:${internal_port}
iptables -C FORWARD -p $proto -d $internal_ip --dport $internal_port -j ACCEPT 2>/dev/null || \\
    iptables -A FORWARD -p $proto -d $internal_ip --dport $internal_port -j ACCEPT
EOF
                done
            else
                cat >> "$IPTABLES_RULES" << EOF
iptables -t nat -C PREROUTING -i $EXTERNAL_INTERFACE -p $protocol --dport $port -j DNAT --to-destination ${internal_ip}:${internal_port} 2>/dev/null || \\
    iptables -t nat -A PREROUTING -i $EXTERNAL_INTERFACE -p $protocol --dport $port -j DNAT --to-destination ${internal_ip}:${internal_port}
iptables -C FORWARD -p $protocol -d $internal_ip --dport $internal_port -j ACCEPT 2>/dev/null || \\
    iptables -A FORWARD -p $protocol -d $internal_ip --dport $internal_port -j ACCEPT
EOF
            fi
        done < "$PORTS_DB"
    fi

    chmod +x "$IPTABLES_RULES"
}

# Restore all rules from database
restore_rules() {
    print_info "Restoring all port forwarding rules..."

    if [[ ! -s "$PORTS_DB" ]]; then
        print_info "No rules to restore"
        return 0
    fi

    # Execute the generated script
    if [[ -x "$IPTABLES_RULES" ]]; then
        bash "$IPTABLES_RULES"
        print_success "Rules restored successfully"
    else
        generate_iptables_script
        bash "$IPTABLES_RULES"
        print_success "Rules generated and restored successfully"
    fi

    log "Restored all port forwarding rules"
}

# Flush all port forwarding rules
flush_rules() {
    print_warning "This will remove ALL port forwarding rules. Are you sure? (y/N)"
    read -n 1 -r
    echo

    if [[ ! $REPLY =~ ^[Yy]$ ]]; then
        print_info "Operation cancelled"
        return 0
    fi

    # Remove each rule
    while IFS=':' read -r port internal_ip internal_port protocol description timestamp; do
        apply_forwarding_rules "$port" "$internal_ip" "$internal_port" "$protocol" "delete"
    done < "$PORTS_DB"

    # Clear database
    > "$PORTS_DB"

    # Regenerate empty script
    generate_iptables_script

    log "Flushed all port forwarding rules"
    print_success "All port forwarding rules removed"
}

# Export rules to JSON
export_rules() {
    local output_file=${1:-/tmp/wg-port-rules.json}

    echo "{" > "$output_file"
    echo "  \"exported\": \"$(date -Iseconds)\"," >> "$output_file"
    echo "  \"wg_interface\": \"$WG_INTERFACE\"," >> "$output_file"
    echo "  \"external_interface\": \"$EXTERNAL_INTERFACE\"," >> "$output_file"
    echo "  \"rules\": [" >> "$output_file"

    local first=true
    while IFS=':' read -r port internal_ip internal_port protocol description timestamp; do
        if [[ "$first" == true ]]; then
            first=false
        else
            echo "," >> "$output_file"
        fi

        cat >> "$output_file" << EOF
    {
      "external_port": $port,
      "internal_ip": "$internal_ip",
      "internal_port": $internal_port,
      "protocol": "$protocol",
      "description": "$description",
      "created": $(date -d "@$timestamp" '+%s' 2>/dev/null || echo "$timestamp")
    }
EOF
    done < "$PORTS_DB"

    echo "" >> "$output_file"
    echo "  ]" >> "$output_file"
    echo "}" >> "$output_file"

    print_success "Rules exported to: $output_file"
}

# Show help
show_help() {
    cat << EOF

${BLUE}WireGuard Port Manager${NC}
Comprehensive port forwarding management for WireGuard clients behind CGNAT

${GREEN}Usage:${NC}
  $(basename "$0") <command> [options]

${GREEN}Commands:${NC}
  ${YELLOW}add${NC} <ext_port> <internal_ip> <int_port> [protocol] [description]
      Add a new port forwarding rule
      Protocol: tcp (default), udp, or both
      Example: $(basename "$0") add 3000 10.7.0.2 3000 tcp "Web Server"

  ${YELLOW}remove${NC} <ext_port>
      Remove a port forwarding rule
      Example: $(basename "$0") remove 3000

  ${YELLOW}list${NC}
      List all port forwarding rules

  ${YELLOW}status${NC} [ext_port]
      Show detailed status of a specific rule or all rules
      Example: $(basename "$0") status 3000

  ${YELLOW}restore${NC}
      Restore all rules from database (useful after reboot)

  ${YELLOW}flush${NC}
      Remove all port forwarding rules

  ${YELLOW}export${NC} [output_file]
      Export rules to JSON file
      Default: /tmp/wg-port-rules.json

  ${YELLOW}install${NC}
      Install systemd service for automatic rule restoration

  ${YELLOW}help${NC}
      Show this help message

${GREEN}Environment Variables:${NC}
  WG_INTERFACE        WireGuard interface name (default: wg0)
  EXTERNAL_INTERFACE  External network interface (default: eth0)

${GREEN}Examples:${NC}
  # Forward external port 8080 to client 10.7.0.2:80
  $(basename "$0") add 8080 10.7.0.2 80 tcp "HTTP Server"

  # Forward external port 25565 to Minecraft server (TCP and UDP)
  $(basename "$0") add 25565 10.7.0.3 25565 both "Minecraft Server"

  # Remove port forwarding for port 8080
  $(basename "$0") remove 8080

  # List all forwarding rules
  $(basename "$0") list

  # Check status of port 8080
  $(basename "$0") status 8080

${GREEN}Files:${NC}
  Configuration:  $CONFIG_DIR
  Database:       $PORTS_DB
  Rules Script:   $IPTABLES_RULES
  Log File:       $LOG_FILE

EOF
}

# Install systemd service
install_service() {
    print_info "Installing systemd service..."

    # Create systemd service file
    cat > /etc/systemd/system/wg-port-manager.service << EOF
[Unit]
Description=WireGuard Port Manager - Restore port forwarding rules
After=network.target wg-quick@${WG_INTERFACE}.service
Wants=wg-quick@${WG_INTERFACE}.service

[Service]
Type=oneshot
ExecStart=${IPTABLES_RULES}
RemainAfterExit=yes
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF

    # Enable and start service
    systemctl daemon-reload
    systemctl enable wg-port-manager.service

    print_success "Systemd service installed and enabled"
    print_info "Rules will be automatically restored on boot"
    print_info "To start now: systemctl start wg-port-manager.service"
}

# Main function
main() {
    check_root
    init_config

    local command=${1:-help}
    shift || true

    case "$command" in
        add)
            if [[ $# -lt 3 ]]; then
                print_error "Usage: $(basename "$0") add <ext_port> <internal_ip> <int_port> [protocol] [description]"
                exit 1
            fi
            add_port "$1" "$2" "$3" "${4:-tcp}" "$5"
            ;;
        remove|delete|rm)
            if [[ $# -lt 1 ]]; then
                print_error "Usage: $(basename "$0") remove <ext_port>"
                exit 1
            fi
            remove_port "$1"
            ;;
        list|ls)
            list_ports
            ;;
        status|show)
            show_status "$1"
            ;;
        restore)
            restore_rules
            ;;
        flush|clear)
            flush_rules
            ;;
        export)
            export_rules "$1"
            ;;
        install)
            install_service
            ;;
        help|--help|-h)
            show_help
            ;;
        *)
            print_error "Unknown command: $command"
            echo "Run '$(basename "$0") help' for usage information"
            exit 1
            ;;
    esac
}

# Run main function
main "$@"
