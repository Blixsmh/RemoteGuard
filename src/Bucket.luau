--!strict
-- Token bucket. Refills `rate` tokens per second up to `burst`.
-- scale lets the caller tighten or loosen limits per player (device trust) without rebuilding the bucket.

export type Bucket = {
	tokens: number,
	last: number,
}

local Bucket = {}

function Bucket.new(burst: number, now: number): Bucket
	return {
		tokens = burst,
		last = now,
	}
end

function Bucket.take(bucket: Bucket, now: number, rate: number, burst: number, cost: number): boolean
	local elapsed = now - bucket.last
	bucket.last = now

	if elapsed > 0 then
		bucket.tokens = math.min(burst, bucket.tokens + elapsed * rate)
	end

	if bucket.tokens >= cost then
		bucket.tokens -= cost
		return true
	end
	return false
end

return Bucket
