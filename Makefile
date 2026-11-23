.DEFAULT_GOAL := help

.PHONY: help build test race

help:
	@printf 'Targets: build, test, race\n'

build:
	go build ./...

test:
	go test ./...

race:
	go test -race -count=1 ./...
