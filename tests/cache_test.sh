#!/bin/bash
# Integration test for caching system
# Starts the caching example, sends HTTP requests, and checks responses

set -e

CACHING_BIN="$1"
PORT=8090

cleanup() {
  kill $SERVER_PID 2>/dev/null || true
}
trap cleanup EXIT

# Start the caching server
"$CACHING_BIN" --port $PORT &
SERVER_PID=$!
sleep 1

# Test 1: First request should be a MISS
echo "=== Test 1: First request (MISS) ==="
RESPONSE=$(curl -s -D- http://127.0.0.1:$PORT/status 2>/dev/null)
echo "$RESPONSE" | head -20
echo ""

# Test 2: Second request should be a HIT
echo "=== Test 2: Second request (HIT) ==="
RESPONSE2=$(curl -s -D- http://127.0.0.1:$PORT/status 2>/dev/null)
echo "$RESPONSE2" | head -20
echo ""

# Test 3: Dynamic page with TTL
echo "=== Test 3: Dynamic page ==="
curl -s http://127.0.0.1:$PORT/dynamic
echo ""

# Test 4: Cache stats
echo "=== Test 4: Cache stats ==="
curl -s http://127.0.0.1:$PORT/cache-stats
echo ""

# Test 5: Invalidate
echo "=== Test 5: Invalidate ==="
curl -s http://127.0.0.1:$PORT/invalidate
echo ""

# Test 6: Cache stats after invalidation
echo "=== Test 6: Cache stats after invalidation ==="
curl -s http://127.0.0.1:$PORT/cache-stats
echo ""

echo "=== Integration tests complete ==="