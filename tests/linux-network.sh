#!/bin/bash
# In the test container (--cap-add NET_ADMIN): packet loss, a network cut, and discovery.
set -u
IP=$(getent ahostsv4 "${1:-host.docker.internal}" | awk 'NR==1{print $1}'); CODE=${2:-482731}
dpkg -i /work/dist/macdisplay-receiver_1.0.0_$(dpkg --print-architecture).deb > /dev/null || exit 1
run() { macdisplay-receiver --host "$IP" --headless "$@" 2>&1; }
run --code "$CODE" --seconds 5 | tail -2
for p in 0.02 0.10; do
  iptables -I INPUT -i eth0 -p udp -m statistic --mode random --probability $p -j DROP
  echo "== $p random loss"; run --seconds 12 | grep -E "received|pattern|keyframe|could not" | sort | uniq -c | sort -rn | cut -c1-230 | head -4
  iptables -nvL INPUT 1 | awk '{print "      dropped packets: " $1}'; iptables -D INPUT 1
done
echo "== network cut for 6 s"; run --seconds 22 > /tmp/cut.log & sleep 6; iptables -I INPUT -i eth0 -j DROP; sleep 6; iptables -D INPUT 1; wait; grep -E "client|state|received" /tmp/cut.log
echo "== discovery (a fake host announced with python-zeroconf)"
cat > /tmp/announce.py <<'P'
import socket, time
from zeroconf import ServiceInfo, Zeroconf
ip = socket.gethostbyname(socket.gethostname())
z = Zeroconf([ip]); i = ServiceInfo("_macdisplay._tcp.local.", "Test Mac._macdisplay._tcp.local.", addresses=[socket.inet_aton(ip)], port=47800, properties={"v": "1", "id": "ab" * 16, "sig": "47801", "w": "1920", "h": "1080", "fps": "60"}, server="testmac.local.")
z.register_service(i); time.sleep(15)
P
python3 /tmp/announce.py & sleep 3; macdisplay-receiver --list --seconds 4 2>/dev/null; echo "list exit code $?"
