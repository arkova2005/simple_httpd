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

# Start the caching server (redirect its stdout log to stderr)
"$CACHING_BIN" --port $PORT >&2 &
SERVER_PID=$!
sleep 1

# Helper: strip CR and dynamic headers from curl output
strip_headers() {
  cat - | tr -d '\r' | grep -v '^ETag:' | grep -v '^Date:'
}

# Test 1: First request should be a MISS
echo "=== Test 1: First request (MISS) ==="
curl -s -D- http://127.0.0.1:$PORT/status 2>/dev/null | strip_headers | head -20
echo ""

# Test 2: Second request should be a HIT
echo "=== Test 2: Second request (HIT) ==="
curl -s -D- http://127.0.0.1:$PORT/status 2>/dev/null | strip_headers | head -20
echo ""

# Test 3: Dynamic page with TTL
echo "=== Test 3: Dynamic page ==="
curl -s http://127.0.0.1:$PORT/dynamic 2>/dev/null | tr -d '\r' | sed 's/ at .*$/ at/'
echo ""

# Test 4: Cache stats
echo "=== Test 4: Cache stats ==="
curl -s http://127.0.0.1:$PORT/cache-stats 2>/dev/null | tr -d '\r'
echo ""

# Test 5: Invalidate
echo "=== Test 5: Invalidate ==="
curl -s http://127.0.0.1:$PORT/invalidate 2>/dev/null | tr -d '\r' | sed 's/ at .*$/ at/'
echo ""

# Test 6: Cache stats after invalidation
echo "=== Test 6: Cache stats after invalidation ==="
curl -s http://127.0.0.1:$PORT/cache-stats 2>/dev/null | tr -d '\r'
echo ""

# Test 7: Fresh HIT with matching If-None-Match → 304
echo "=== Test 7: Conditional request (matching ETag) ==="
RAW=$(curl -s -D- http://127.0.0.1:$PORT/status 2>/dev/null)
ETAG=$(echo "$RAW" | grep -i '^ETag:' | sed 's/^ETag: *//i' | tr -d '\r' | head -1)
curl -s -D- -H "If-None-Match: $ETAG" http://127.0.0.1:$PORT/status 2>/dev/null | strip_headers | head -20
echo ""

# Test 8: Fresh HIT with non-matching If-None-Match → 200
echo "=== Test 8: Conditional request (non-matching ETag) ==="
curl -s -D- -H 'If-None-Match: "nonexistent"' http://127.0.0.1:$PORT/status 2>/dev/null | strip_headers | head -20
echo ""

# Test 9: If-Match mismatch → 412
echo "=== Test 9: If-Match mismatch ==="
curl -s -D- -H 'If-Match: "wrong"' http://127.0.0.1:$PORT/status 2>/dev/null | strip_headers | head -20
echo ""

# Test 10: Request with Cookie → bypassed
echo "=== Test 10: Request with Cookie ==="
curl -s -D- -H 'Cookie: session=abc' http://127.0.0.1:$PORT/status 2>/dev/null | strip_headers | head -10
echo ""

# Test 11: Request with Authorization → bypassed
echo "=== Test 11: Request with Authorization ==="
curl -s -D- -H 'Authorization: Bearer token123' http://127.0.0.1:$PORT/status 2>/dev/null | strip_headers | head -10
echo ""

echo "=== Integration tests complete ==="