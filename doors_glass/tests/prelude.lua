-- prelude.lua: assertion helpers shared by every test harness (run_tests.mjs puts it after the stub)
__SCRIPTS = __SCRIPTS or {}
local __PASS, __FAILS = 0, {}
function check(name, cond, detail)
	if cond then
		__PASS += 1
	else
		__FAILS[#__FAILS + 1] = name .. (detail ~= nil and (" -- " .. tostring(detail)) or "")
		print("FAIL " .. __FAILS[#__FAILS])
	end
end
function near(a, b, eps)
	return type(a) == "number" and type(b) == "number" and math.abs(a - b) <= (eps or 1e-6)
end
function nearV3(a, b, eps)
	return a ~= nil and b ~= nil and near(a.X, b.X, eps) and near(a.Y, b.Y, eps) and near(a.Z, b.Z, eps)
end
function finish(label)
	local kinds = 0
	for _ in pairs(__HARNESS.counts) do kinds += 1 end
	print(string.format("TESTS %s: %d passed, %d failed", label, __PASS, #__FAILS))
	for _, f in ipairs(__FAILS) do print("  FAIL " .. f) end
	print(string.format("STUB FINDINGS %s: %d kinds", label, kinds))
	for k, n in pairs(__HARNESS.counts) do print(string.format("  finding %s x%d", k, n)) end
	for _, f in ipairs(__HARNESS.findings) do print("   " .. f) end
end
