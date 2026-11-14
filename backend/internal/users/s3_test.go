package users

import (
	"context"
	"strings"
	"testing"
)

func TestS3PresignSignsTypeAndLength(t *testing.T) {
	t.Setenv("AWS_ACCESS_KEY_ID", "AKIDTEST")
	t.Setenv("AWS_SECRET_ACCESS_KEY", "secret")
	p, err := NewS3Presigner(context.Background(), "photos", "ap-south-1", "")
	if err != nil {
		t.Fatal(err)
	}
	url, h, _, err := p.PresignPut(context.Background(), "users/u/x.png", "image/png", 1234)
	if err != nil {
		t.Fatal(err)
	}
	if h["Content-Type"] != "image/png" || h["Content-Length"] != "1234" {
		t.Fatalf("headers %v", h)
	}
	if !strings.Contains(url, "users/u/x.png") || !strings.Contains(url, "content-length") || !strings.Contains(url, "X-Amz-Signature=") {
		t.Fatalf("url %s", url)
	}
}
