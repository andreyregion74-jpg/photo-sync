package certs

import "testing"

func TestEnsureIsStable(t *testing.T) {
	d := t.TempDir()
	_, fp1, err := Ensure(d)
	if err != nil {
		t.Fatal(err)
	}
	_, fp2, err := Ensure(d)
	if err != nil {
		t.Fatal(err)
	}
	if fp1 != fp2 || len(fp1) != 64 {
		t.Fatalf("%s %s", fp1, fp2)
	}
}
