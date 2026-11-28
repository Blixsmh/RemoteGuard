--!strict
-- Argument validators. Each one takes a value and returns ok plus a reason when it fails.
-- Containers prefix child failures with the key so you get things like "settings.volume: expected number".

export type Validator = (value: any) -> (boolean, string?)

local Schema = {}

local function isFinite(n: number): boolean
	return n == n and n ~= math.huge and n ~= -math.huge
end

local function describe(value: any): string
	local kind = typeof(value)
	if kind == "Instance" then
		return value.ClassName
	end
	return kind
end

local function fail(expected: string, value: any): (boolean, string?)
	return false, `expected {expected}, got {describe(value)}`
end

function Schema.number(opts: { min: number?, max: number?, integer: boolean? }?): Validator
	local min = opts and opts.min
	local max = opts and opts.max
	local integer = opts and opts.integer

	return function(value)
		if type(value) ~= "number" then
			return fail("number", value)
		end
		if not isFinite(value) then
			return false, "number is NaN or infinite"
		end
		if integer and value % 1 ~= 0 then
			return false, "expected an integer"
		end
		if min and value < min then
			return false, `number below {min}`
		end
		if max and value > max then
			return false, `number above {max}`
		end
		return true
	end
end

function Schema.integer(opts: { min: number?, max: number? }?): Validator
	return Schema.number({
		min = opts and opts.min,
		max = opts and opts.max,
		integer = true,
	})
end

function Schema.string(opts: { min: number?, max: number?, pattern: string?, allowInvalidUtf8: boolean? }?): Validator
	local min = opts and opts.min
	-- strings with no cap are a cheap way to make the server do extra work, so default to something sane
	local max = (opts and opts.max) or 200
	local pattern = opts and opts.pattern
	local allowInvalid = opts and opts.allowInvalidUtf8

	return function(value)
		if type(value) ~= "string" then
			return fail("string", value)
		end
		if #value > max then
			return false, `string longer than {max} bytes`
		end
		if min and #value < min then
			return false, `string shorter than {min} bytes`
		end
		if not allowInvalid and utf8.len(value) == nil then
			return false, "string is not valid utf8"
		end
		if pattern and not string.find(value, pattern) then
			return false, "string does not match pattern"
		end
		return true
	end
end

function Schema.boolean(): Validator
	return function(value)
		if type(value) ~= "boolean" then
			return fail("boolean", value)
		end
		return true
	end
end

function Schema.vector3(opts: { maxMagnitude: number? }?): Validator
	local maxMagnitude = opts and opts.maxMagnitude

	return function(value)
		if typeof(value) ~= "Vector3" then
			return fail("Vector3", value)
		end
		if not (isFinite(value.X) and isFinite(value.Y) and isFinite(value.Z)) then
			return false, "Vector3 has NaN or infinite parts"
		end
		if maxMagnitude and value.Magnitude > maxMagnitude then
			return false, `Vector3 magnitude above {maxMagnitude}`
		end
		return true
	end
end

-- Handy for look directions: checks the vector is roughly length 1.
function Schema.unitVector3(tolerance: number?): Validator
	local slack = tolerance or 0.01
	local base = Schema.vector3()

	return function(value)
		local ok, reason = base(value)
		if not ok then
			return ok, reason
		end
		if math.abs(value.Magnitude - 1) > slack then
			return false, "Vector3 is not a unit vector"
		end
		return true
	end
end

function Schema.vector2(opts: { maxMagnitude: number? }?): Validator
	local maxMagnitude = opts and opts.maxMagnitude

	return function(value)
		if typeof(value) ~= "Vector2" then
			return fail("Vector2", value)
		end
		if not (isFinite(value.X) and isFinite(value.Y)) then
			return false, "Vector2 has NaN or infinite parts"
		end
		if maxMagnitude and value.Magnitude > maxMagnitude then
			return false, `Vector2 magnitude above {maxMagnitude}`
		end
		return true
	end
end

function Schema.cframe(opts: { maxPosition: number? }?): Validator
	local maxPosition = opts and opts.maxPosition

	return function(value)
		if typeof(value) ~= "CFrame" then
			return fail("CFrame", value)
		end
		for _, component in { value:GetComponents() } do
			if not isFinite(component) then
				return false, "CFrame has NaN or infinite parts"
			end
		end
		if maxPosition and value.Position.Magnitude > maxPosition then
			return false, `CFrame position above {maxPosition}`
		end
		return true
	end
end

function Schema.instance(className: string?, opts: { descendantOf: Instance?, exact: boolean? }?): Validator
	local ancestor = opts and opts.descendantOf
	local exact = opts and opts.exact

	return function(value)
		if typeof(value) ~= "Instance" then
			return fail(className or "Instance", value)
		end
		if className then
			local matches = if exact then value.ClassName == className else value:IsA(className)
			if not matches then
				return fail(className, value)
			end
		end
		if ancestor and not value:IsDescendantOf(ancestor) then
			return false, `instance is not inside {ancestor:GetFullName()}`
		end
		return true
	end
end

function Schema.enum(enumType: Enum): Validator
	return function(value)
		if typeof(value) ~= "EnumItem" or value.EnumType ~= enumType then
			return fail(tostring(enumType), value)
		end
		return true
	end
end

function Schema.buffer(opts: { max: number? }?): Validator
	local max = (opts and opts.max) or 1024

	return function(value)
		if type(value) ~= "buffer" then
			return fail("buffer", value)
		end
		if buffer.len(value) > max then
			return false, `buffer larger than {max} bytes`
		end
		return true
	end
end

function Schema.literal(...: any): Validator
	local allowed = table.pack(...)

	return function(value)
		for i = 1, allowed.n do
			if allowed[i] == value then
				return true
			end
		end
		return false, "value is not one of the allowed options"
	end
end

function Schema.optional(inner: Validator): Validator
	return function(value)
		if value == nil then
			return true
		end
		return inner(value)
	end
end

function Schema.union(...: Validator): Validator
	local options = { ... }

	return function(value)
		for _, check in options do
			if check(value) then
				return true
			end
		end
		return false, `{describe(value)} did not match any allowed type`
	end
end

function Schema.array(inner: Validator, opts: { min: number?, max: number? }?): Validator
	local min = opts and opts.min
	local max = (opts and opts.max) or 64

	return function(value)
		if type(value) ~= "table" then
			return fail("array", value)
		end

		-- count keys first and bail early, a huge table shouldn't get fully walked
		local count = 0
		for key in value do
			count += 1
			if count > max then
				return false, `array longer than {max}`
			end
			if type(key) ~= "number" or key % 1 ~= 0 or key < 1 then
				return false, "array has non-index keys"
			end
		end
		if count ~= #value then
			return false, "array has holes"
		end
		if min and count < min then
			return false, `array shorter than {min}`
		end

		for i = 1, count do
			local ok, reason = inner(value[i])
			if not ok then
				return false, `[{i}]: {reason}`
			end
		end
		return true
	end
end

function Schema.map(keyCheck: Validator, valueCheck: Validator, opts: { max: number? }?): Validator
	local max = (opts and opts.max) or 64

	return function(value)
		if type(value) ~= "table" then
			return fail("table", value)
		end

		local count = 0
		for key, item in value do
			count += 1
			if count > max then
				return false, `table has more than {max} entries`
			end
			local keyOk, keyReason = keyCheck(key)
			if not keyOk then
				return false, `key {tostring(key)}: {keyReason}`
			end
			local ok, reason = valueCheck(item)
			if not ok then
				return false, `{tostring(key)}: {reason}`
			end
		end
		return true
	end
end

-- Fixed shape table. Unknown keys are rejected unless you pass { allowExtra = true }.
function Schema.struct(shape: { [string]: Validator }, opts: { allowExtra: boolean? }?): Validator
	local allowExtra = opts and opts.allowExtra
	local fieldCount = 0
	for _ in shape do
		fieldCount += 1
	end

	return function(value)
		if type(value) ~= "table" then
			return fail("table", value)
		end

		if not allowExtra then
			local count = 0
			for key in value do
				count += 1
				if count > fieldCount or type(key) ~= "string" or shape[key] == nil then
					return false, `unexpected key {tostring(key)}`
				end
			end
		end

		for key, check in shape do
			local ok, reason = check(value[key])
			if not ok then
				return false, `{key}: {reason}`
			end
		end
		return true
	end
end

-- Anything goes, use it sparingly. Still refuses functions and threads which can't come from a client anyway.
function Schema.any(): Validator
	return function(value)
		local kind = type(value)
		if kind == "function" or kind == "thread" then
			return fail("data", value)
		end
		return true
	end
end

function Schema.custom(check: (any) -> boolean, reason: string?): Validator
	return function(value)
		if check(value) then
			return true
		end
		return false, reason or "custom check failed"
	end
end

return Schema
