// SPDX-License-Identifier: Apache-2.0
module petstore

go 1.26.0

require (
	cloud.google.com/go v0.121.4
	github.com/andybalholm/brotli v1.2.1
	github.com/google/uuid v1.6.0
	github.com/klauspost/compress v1.20.2
	github.com/shopspring/decimal v1.6.0
	go.opentelemetry.io/otel v1.48.0
	go.opentelemetry.io/otel/metric v1.48.0
	go.opentelemetry.io/otel/trace v1.48.0
	github.com/testcontainers/testcontainers-go v0.37.0
	go.opentelemetry.io/otel/exporters/otlp/otlptrace v1.48.0 // indirect
	go.opentelemetry.io/otel/sdk v1.48.0
	go.opentelemetry.io/otel/sdk/metric v1.48.0
)

tool (
	github.com/boumenot/gocover-cobertura
	gotest.tools/gotestsum
	honnef.co/go/tools/cmd/staticcheck
	mvdan.cc/gofumpt
)
