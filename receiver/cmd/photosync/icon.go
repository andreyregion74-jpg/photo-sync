package main

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/color"
	"image/png"
)

// trayIcon draws a 32×32 icon (blue rounded square, white "photo" circle) as ICO bytes.
func trayIcon() []byte {
	const n = 32
	img := image.NewRGBA(image.Rect(0, 0, n, n))
	blue := color.RGBA{0x1f, 0x6f, 0xeb, 0xff}
	for y := 0; y < n; y++ {
		for x := 0; x < n; x++ {
			cx, cy := float64(x)-15.5, float64(y)-15.5
			corner := (abs(cx) > 11 && abs(cy) > 11) && (abs(cx)-11)*(abs(cx)-11)+(abs(cy)-11)*(abs(cy)-11) > 4.5*4.5
			if corner {
				continue
			}
			c := blue
			if d := cx*cx + cy*cy; d < 7*7 && d > 4*4 {
				c = color.RGBA{0xff, 0xff, 0xff, 0xff}
			}
			img.Set(x, y, c)
		}
	}
	var p bytes.Buffer
	png.Encode(&p, img)
	var ico bytes.Buffer
	binary.Write(&ico, binary.LittleEndian, []uint16{0, 1, 1})
	ico.Write([]byte{n, n, 0, 0})
	binary.Write(&ico, binary.LittleEndian, []uint16{1, 32})
	binary.Write(&ico, binary.LittleEndian, []uint32{uint32(p.Len()), 22})
	ico.Write(p.Bytes())
	return ico.Bytes()
}

func abs(f float64) float64 {
	if f < 0 {
		return -f
	}
	return f
}
