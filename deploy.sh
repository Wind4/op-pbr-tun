#!/bin/bash

ssh root@172.16.10.254 "/etc/init.d/pbr-tun stop"
scp -O -r ./root/* root@172.16.10.254:/
ssh root@172.16.10.254 "chmod +x /etc/init.d/pbr-tun && chmod +x /etc/hotplug.d/iface/70-pbr-tun"
ssh root@172.16.10.254 "/etc/init.d/pbr-tun start"