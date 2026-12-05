// Package discovery announces the receiver on the LAN via mDNS so the phone
// finds it even after the PC's IP address changes.
package discovery

import "github.com/grandcat/zeroconf"

// Service is the mDNS service type of the receiver.
const Service = "_photosync._tcp"

// Advertise registers instance pc on port with TXT fp=<first 16 of fp>, v=1.
func Advertise(pc string, port int, fp string) (stop func(), err error) {
	short := fp
	if len(short) > 16 {
		short = short[:16]
	}
	s, err := zeroconf.Register(pc, Service, "local.", port, []string{"fp=" + short, "v=1"}, nil)
	if err != nil {
		return nil, err
	}
	return s.Shutdown, nil
}
