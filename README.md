
# Zabbix Installer

Unified installer for Zabbix Agent 2 (native) or a full Zabbix stack (server, web, agent, MySQL) using Podman or Docker containers.

## Usage

```bash
./zabbix-installer.sh <mode> [options]
```

### Modes

- **agent** `<server_ip> <server_port> <listen_port> <hostname>`
	- Installs Zabbix Agent 2 natively on the host using DNF/RPM.
	- Example:
		```bash
		./zabbix-installer.sh agent 192.168.100.20 10051 10050 myhost
		```

- **stack** `[option]`
	- Manages the full Zabbix stack (server, web, agent, MySQL) in containers.
	- Options:
		- `-i`, `--install` (default): Full install of the stack
		- `-c`, `--cleanup`: Remove all stack containers and network
		- `-s`, `--status`: Show status of stack containers and network
	- Examples:
		```bash
		./zabbix-installer.sh stack           # Full install (default)
		./zabbix-installer.sh stack -i        # Full install
		./zabbix-installer.sh stack -c        # Cleanup
		./zabbix-installer.sh stack -s        # Status
		```

- **help** or `-h`, `--help`
	- Show help message

## Features

- Native Zabbix Agent 2 install (RPM/DNF, systemd, firewall config)
- Full Zabbix stack in containers (Podman or Docker auto-detected)
- Auto-registration and host group setup for Zabbix
- Cleanup and status commands for easy management

## Requirements

- For agent mode: RHEL/CentOS/Rocky/Alma 9+ with DNF and systemd
- For stack mode: Podman or Docker installed and running

## Access

- Zabbix Web: [http://localhost:8080](http://localhost:8080)
	- Username: `Admin`
	- Password: `zabbix`

## License

MIT



