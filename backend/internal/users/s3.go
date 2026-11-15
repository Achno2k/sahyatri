package users

import (
	"context"
	"net/http"
	"time"

	"github.com/aws/aws-sdk-go-v2/aws"
	awsconfig "github.com/aws/aws-sdk-go-v2/config"
	"github.com/aws/aws-sdk-go-v2/service/s3"
)

const presignTTL = 15 * time.Minute

// S3Presigner presigns PUTs to a bucket. Content-Type and Content-Length are signed,
// so the upload must match the requested type and size exactly.
type S3Presigner struct {
	bucket string
	client *s3.PresignClient
}

// NewS3Presigner uses the default AWS credential chain. endpoint is optional (e.g. MinIO).
func NewS3Presigner(ctx context.Context, bucket, region, endpoint string) (*S3Presigner, error) {
	cfg, err := awsconfig.LoadDefaultConfig(ctx, awsconfig.WithRegion(region))
	if err != nil {
		return nil, err
	}
	client := s3.NewFromConfig(cfg, func(o *s3.Options) {
		if endpoint != "" {
			o.BaseEndpoint = aws.String(endpoint)
			o.UsePathStyle = true
		}
	})
	return &S3Presigner{bucket: bucket, client: s3.NewPresignClient(client)}, nil
}

func (p *S3Presigner) PresignPut(ctx context.Context, key, contentType string, size int64) (string, map[string]string, time.Time, error) {
	req, err := p.client.PresignPutObject(ctx, &s3.PutObjectInput{
		Bucket: aws.String(p.bucket), Key: aws.String(key), ContentType: aws.String(contentType), ContentLength: aws.Int64(size),
	}, s3.WithPresignExpires(presignTTL))
	if err != nil {
		return "", nil, time.Time{}, err
	}
	headers := map[string]string{}
	for k, v := range req.SignedHeader {
		if k != "Host" && len(v) > 0 {
			headers[http.CanonicalHeaderKey(k)] = v[0]
		}
	}
	return req.URL, headers, time.Now().Add(presignTTL), nil
}
