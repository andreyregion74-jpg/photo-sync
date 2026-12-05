package config

import "testing"

func TestLoadMissingReturnsDefault(t *testing.T) {
	c, err := Load(t.TempDir())
	if err != nil || c.Port != 47833 || c.PairPort != 47834 || c.PhotoDir != "" {
		t.Fatalf("%+v %v", c, err)
	}
}

func TestSaveLoadRoundTrip(t *testing.T) {
	d := t.TempDir()
	in := Config{PhotoDir: `D:\Фото с телефона`, Port: 50000, PairPort: 50001, PCName: "PC"}
	if err := Save(d, in); err != nil {
		t.Fatal(err)
	}
	out, _ := Load(d)
	if out != in {
		t.Fatalf("%+v", out)
	}
}
