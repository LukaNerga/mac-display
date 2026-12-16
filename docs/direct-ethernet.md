# Direct Ethernet cable

> Designed for, but **not yet tested with a real cable**: no second computer was available. The parts it relies on were
> tested separately (listening on all interfaces, discovery per interface, typing the address by hand).

1. Connect the two computers with any Ethernet cable. MacBooks without a port need a USB-C adapter. Modern ports need no
   crossover cable.
2. Wait about 30 seconds. With no router, both sides give themselves a `169.254.x.x` address.
   - Mac: automatic.
   - Ubuntu: Settings > Network > Wired > gear > IPv4 > **Link-Local Only** > Apply, then switch the connection off and on.
     Or: `nmcli con mod "Wired connection 1" ipv4.method link-local && nmcli con up "Wired connection 1"`
   - Windows: automatic.
3. The Mac's window lists its `169.254...` address first, because wired addresses come before Wi-Fi.
4. Use the receiver as usual. If the Mac does not appear in the list, type that address.

If link-local does not work, set fixed addresses: Mac `10.77.0.1`, other computer `10.77.0.2`, mask `255.255.255.0`, no
router. Then connect to `10.77.0.1`.

Wi-Fi can stay on for Internet access on both computers.
