package main

import (
	"fmt"
	"log"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/vishvananda/netlink"
)

const (
	ipAddress = "192.168.1.100/24"
	gateway   = "192.168.1.254"
)

var (
	ifaceMu      sync.RWMutex
	currentIface string
)

func main() {
	log.Printf("Starting WiFi Manager")

	// 1. Start wpa_supplicant in the background.
	go runWpaSupplicant()

	// 2. Monitoring loop.
	lastIface := ""
	lastModuleWaiting := false
	lastBindResult := ""

	for {
		iface := findWifiInterface()
		setCurrentIface(iface)

		if iface == "" {
			if _, err := os.Stat("/sys/module/brcmfmac_cyw"); err != nil {
				if !lastModuleWaiting {
					log.Printf("Waiting for brcmfmac_cyw module before rebinding SDIO device...")
					lastModuleWaiting = true
				}
			} else {
				lastModuleWaiting = false

				bindResult := ensureSDIOBound()
				if bindResult != "" && bindResult != lastBindResult {
					log.Printf("%s", bindResult)
					lastBindResult = bindResult
				}
			}

			if lastIface != "" {
				log.Printf("WiFi interface %s disappeared, waiting for it to return...", lastIface)
				lastIface = ""
			}

			time.Sleep(2 * time.Second)
			continue
		}

		lastModuleWaiting = false
		lastBindResult = ""

		if iface != lastIface {
			log.Printf("Using WiFi interface %s", iface)
			lastIface = iface
		}

		ensureNetworkConfig(iface)
		time.Sleep(5 * time.Second)
	}
}

func setCurrentIface(name string) {
	ifaceMu.Lock()
	currentIface = name
	ifaceMu.Unlock()
}

func getCurrentIface() string {
	ifaceMu.RLock()
	defer ifaceMu.RUnlock()

	return currentIface
}

func findWifiInterface() string {
	entries, err := os.ReadDir("/sys/class/net")
	if err != nil {
		return ""
	}

	var fallback string

	for _, entry := range entries {
		name := entry.Name()

		if _, err = os.Stat(filepath.Join("/sys/class/net", name, "phy80211")); err == nil {
			return name
		}

		if fallback == "" && strings.HasPrefix(name, "wl") {
			fallback = name
		}
	}

	return fallback
}

func ensureSDIOBound() string {
	entries, err := os.ReadDir("/sys/bus/sdio/devices")
	if err != nil {
		return fmt.Sprintf("error reading SDIO devices: %v", err)
	}

	if len(entries) == 0 {
		return "no SDIO devices found while waiting for WiFi interface"
	}

	bindPath := "/sys/bus/sdio/drivers/brcmfmac/bind"
	if _, err = os.Stat(bindPath); err != nil {
		return fmt.Sprintf("brcmfmac bind path is unavailable: %v", err)
	}

	var results []string

	for _, entry := range entries {
		dev := entry.Name()

		if _, statErr := os.Stat(filepath.Join("/sys/bus/sdio/devices", dev, "driver")); statErr == nil {
			continue
		}

		f, openErr := os.OpenFile(bindPath, os.O_WRONLY, 0)
		if openErr != nil {
			results = append(results, fmt.Sprintf("cannot open brcmfmac bind for %s: %v", dev, openErr))
			continue
		}

		_, writeErr := f.WriteString(dev)
		closeErr := f.Close()

		if writeErr != nil {
			results = append(results, fmt.Sprintf("binding SDIO device %s failed: %v", dev, writeErr))
		} else if closeErr != nil {
			results = append(results, fmt.Sprintf("closing brcmfmac bind after %s failed: %v", dev, closeErr))
		} else {
			results = append(results, fmt.Sprintf("requested bind of SDIO device %s to brcmfmac", dev))
		}
	}

	if len(results) == 0 {
		return "SDIO devices are already bound to brcmfmac; waiting for interface"
	}

	return strings.Join(results, "; ")
}

func runWpaSupplicant() {
	for {
		ifaceName := getCurrentIface()
		if ifaceName == "" {
			time.Sleep(time.Second)
			continue
		}

		log.Printf("Launching wpa_supplicant on %s...", ifaceName)
		cmd := exec.Command("/usr/sbin/wpa_supplicant", "-i", ifaceName, "-c", "/etc/wpa_supplicant.conf")
		cmd.Stdout = os.Stdout
		cmd.Stderr = os.Stderr

		if err := cmd.Run(); err != nil {
			log.Printf("wpa_supplicant exited with error: %v. Restarting in 5s...", err)
		}
		time.Sleep(5 * time.Second)
	}
}

func ensureNetworkConfig(ifaceName string) {
	link, err := netlink.LinkByName(ifaceName)
	if err != nil {
		log.Printf("Waiting for interface %s...", ifaceName)
		return
	}

	// 1. Force Link Up.
	if link.Attrs().Flags&net.FlagUp == 0 {
		log.Printf("Setting %s UP", ifaceName)
		_ = netlink.LinkSetUp(link)
	}

	// 2. Ensure IP is assigned (Mandatory for the route to exist).
	addr, _ := netlink.ParseAddr(ipAddress)
	// AddrReplace is idempotent; it won't spam if the IP is already there.
	if err := netlink.AddrReplace(link, addr); err != nil {
		log.Printf("Error ensuring IP: %v", err)
	}

	// 3. Check for the Default Route.
	routes, err := netlink.RouteList(link, netlink.FAMILY_V4)
	if err != nil {
		return
	}

	gwIP := net.ParseIP(gateway)
	hasRoute := false
	for _, r := range routes {
		// A default route has a nil Dst or 0.0.0.0/0.
		isDefault := r.Dst == nil || r.Dst.IP.IsUnspecified()

		// Match gateway and ensure it's on our specific link.
		if isDefault && r.Gw != nil && r.Gw.Equal(gwIP) {
			hasRoute = true
			break
		}
	}

	if !hasRoute {
		log.Printf("Route not found. Adding default route via %s (Onlink=true)", gateway)

		err := netlink.RouteReplace(&netlink.Route{
			LinkIndex: link.Attrs().Index,
			Gw:        gwIP,
			Dst:       nil,
			// Flags: netlink.FLAG_ONLINK is crucial here.
			// It tells the kernel to ignore the fact that the carrier is "down".
			Flags: int(netlink.FLAG_ONLINK),
		})

		if err != nil {
			log.Printf("Error adding route: %v", err)
		}
	}
}
