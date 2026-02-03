# Makefile for SPSCRingBuffer

# Compiler and flags
SWIFT := swiftc
SWIFTFLAGS := -O -whole-module-optimization
SOURCE := Contents.swift
OUTPUT := spsc_ringbuffer

# Default target: build and run in release mode
.PHONY: all
all: build run

# Build in release mode
.PHONY: build
build:
	@echo "Building in release mode..."
	$(SWIFT) $(SWIFTFLAGS) $(SOURCE) -o $(OUTPUT)

# Run the compiled binary
.PHONY: run
run: build
	@echo "Running tests and benchmarks..."
	./$(OUTPUT)

# Compile and run in one step (useful for quick testing)
.PHONY: test
test: run

# Clean build artifacts
.PHONY: clean
clean:
	@echo "Cleaning build artifacts..."
	rm -f $(OUTPUT)

# Run in debug mode (no optimization)
.PHONY: debug
debug:
	@echo "Running in debug mode..."
	swift $(SOURCE)

# Show help
.PHONY: help
help:
	@echo "SPSCRingBuffer Makefile targets:"
	@echo "  make (or make all)  - Build and run in release mode"
	@echo "  make build          - Compile in release mode"
	@echo "  make run            - Build and run tests/benchmarks"
	@echo "  make test           - Alias for 'make run'"
	@echo "  make debug          - Run in debug mode (interpreted)"
	@echo "  make clean          - Remove build artifacts"
	@echo "  make help           - Show this help message"
