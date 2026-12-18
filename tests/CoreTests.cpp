// Unit tests of the add-on's portable modules: the expression evaluator, the constant buffer packing, the manifest checks and the UI
// profile files. Builds and runs on any OS (Docs/tooling.md).
#include "../addon/Core/ApiTranslation.hpp"
#include "../addon/Core/ExprEval.hpp"
#include "../addon/Manifest/ManifestLoader.hpp"
#include "../addon/UIExclusion/ProfileStorage.hpp"

#include "../addon/Core/DepthSample.hpp"
#include <cstdio>
#include <fstream>
#include <map>
#include <iterator>

using namespace crcgi;

static int g_failed = 0, g_passed = 0;
static void check(bool ok, const char *what)
{
	(ok ? g_passed : g_failed)++;
	std::printf("%s  %s\n", ok ? "pass" : "FAIL", what);
}

static bool eval(const char *expr, std::map<std::string, ExprValue> vars, ExprValue &out, std::string &err)
{
	return evaluate(expr, [&](std::string_view n, ExprValue &v) {
		const auto it = vars.find(std::string(n));
		if (it == vars.end())
			return false;
		v = it->second;
		return true;
	}, out, err);
}

static void write(const std::filesystem::path &p, const std::string &text)
{
	std::ofstream(p, std::ios::binary) << text;
}

int main(int argc, char **argv)
{
	const auto I = ExprValue::from_int;
	ExprValue v;
	std::string err;

	// ---- expressions
	check(eval("1920 / 4", {}, v, err) && v.is_int && v.i == 480, "integer division stays integer (1920 / 4 = 480)");
	check(eval("7 / 2", {}, v, err) && v.is_int && v.i == 3, "integer division truncates (7 / 2 = 3)");
	check(eval("-7 / 2", {}, v, err) && v.i == -3, "toward zero like the preprocessor (-7 / 2 = -3)");
	check(eval("1.0 / 4", {}, v, err) && !v.is_int && v.d == 0.25, "a float makes it a float division");
	check(eval("D > 0 ? W / D : 1", { { "D", I(0) }, { "W", I(100) } }, v, err) && v.i == 1, "'?:' does not evaluate the branch it does not take");
	check(eval("D == 0 || W / D > 1", { { "D", I(0) }, { "W", I(100) } }, v, err) && v.i == 1, "'||' short-circuits");
	check(eval("D != 0 && W / D > 1", { { "D", I(0) }, { "W", I(100) } }, v, err) && v.i == 0, "'&&' short-circuits");
	check(!eval("W / D", { { "D", I(0) }, { "W", I(100) } }, v, err) && err == "division by zero", "a division by zero that is evaluated is an error");
	check(!eval("X + 1", {}, v, err) && err.find("unknown name 'X'") != std::string::npos, "an unknown name is an error");
	check(eval("defined(X) ? 1 : 2", {}, v, err) && v.i == 2 && eval("defined(W)", { { "W", I(1) } }, v, err) && v.i == 1, "defined()");
	check(eval("((1 + 2) * 3) % 4 == 1 && !(2 < 1)", {}, v, err) && v.i == 1, "precedence, parentheses, %, !");
	check(eval("(((RC_HALF_W + RC_PAD - 1) / RC_PAD) * RC_PAD)", { { "RC_HALF_W", I(480) }, { "RC_PAD", I(32) } }, v, err) && v.i == 480,
		"the effect's RC_TEX_W rounding");
	check(!eval("1 +", {}, v, err) && !eval("(1", {}, v, err) && !eval("1 2", {}, v, err), "syntax errors are reported");

	// ---- constant buffer packing (HLSL rules)
	ConstantLayout l;
	check(layout_constants({ { "a", "float" }, { "b", "float3" } }, l, err) && l.fields[1].offset == 4 && l.size == 16,
		"float then float3 share a 16-byte row (HLSL, not std140)");
	check(layout_constants({ { "a", "float2" }, { "b", "float3" } }, l, err) && l.fields[1].offset == 16 && l.size == 32,
		"a float3 that would cross a row starts the next one");
	check(layout_constants({ { "a", "float3" }, { "b", "float" }, { "c", "bool" }, { "d", "int2" } }, l, err) &&
		l.fields[1].offset == 12 && l.fields[2].offset == 16 && l.fields[3].offset == 20 && l.size == 32, "mixed scalars and vectors");
	check(!layout_constants({ { "a", "float4x4" } }, l, err), "matrices are refused");

	// Exercise the real interface as well as the small negative fixtures.
	if (argc == 2)
	{
		const auto folder = std::filesystem::path(argv[1]) / "Compute Shader";
		Manifest live;
		const bool loaded = load_manifest(folder / "CRCGI_v4_0.compute.ini", live, err);
		check(loaded && live.textures.size() == 83 && live.passes.size() == 44, "the release manifest loads in the native reader");
		std::ifstream stream(folder / live.compute_file, std::ios::binary);
		const std::string source((std::istreambuf_iterator<char>(stream)), std::istreambuf_iterator<char>());
		for (int divisor : { 1, 2, 4 })
		{
			ResolvedManifest result;
			const bool ok = loaded && !source.empty() && resolve_manifest(live, source, 1919, 1079,
				[divisor](const std::string &key, std::string &val) {
					if (key != "CRCGI_RESOLUTION_DIVISOR") return false;
					val = std::to_string(divisor);
					return true;
				}, result, err);
			if (!ok) std::fprintf(stderr, "%s\n", err.c_str());
			check(ok, ("release manifest resolves at odd size and divisor " + std::to_string(divisor)).c_str());
		}
	}

	// ---- manifest checks
	const std::filesystem::path dir = std::filesystem::temp_directory_path() / "crcgi_core_tests";
	std::filesystem::create_directories(dir);
	const std::string good =
		"[Shader]\nTargetFX = T.fx\nTechnique = T\nComputeFile = T.hlsl\nEnableMacro = T_ON\n"
		"[Preprocessor]\nDIV = 4\n[Derived]\nW = BUFFER_WIDTH / DIV\n[ConstantBuffer]\nGain = float\n"
		"[Texture.A]\nRegister = 3\nWidth = W\nHeight = 8\nFormat = RGBA16F\nMipLevels = 3\n"
		"[Texture.APrev]\nRegister = 4\nWidth = W\nHeight = 8\nFormat = RGBA16F\nHistoryOf = A\n"
		"[Pass.P]\nKernel = CS_P\nDispatchX = (W + 7) / 8\nSRVs = *\nUAV0 = A\nCondition = Gain > 0.5\n";
	write(dir / "good.compute.ini", good);
	Manifest m;
	check(load_manifest(dir / "good.compute.ini", m, err), ("a valid manifest loads " + err).c_str());
	ResolvedManifest r;
	const bool resolved = resolve_manifest(m, "src", 1920, 1080, [](const std::string &n, std::string &val) {
		if (n == "DIV") { val = "2"; return true; } return false; }, r, err);
	check(resolved && r.textures[0].width == 960 && r.textures[0].levels == 3 && r.passes[0].groups[0] == 120,
		"ReShade's value of a definition wins over the default (DIV = 2: 960 wide, 120 groups)");
	check(resolved && r.textures[1].is_history && r.textures[1].history_partner == 0 && r.textures[1].levels == 3,
		"a history texture pairs with its current-frame texture and takes its mips");
	check(resolved && r.passes[0].runtime_conditions.size() == 1 && !r.passes[0].reads[0] && r.passes[0].reads[1],
		"a condition on a uniform is per frame; a pass does not read what it writes");
	check(resolved && !pass_enabled(r, r.passes[0], [](std::string_view, ExprValue &o) { o = ExprValue::from_double(0.25); return true; }) &&
		pass_enabled(r, r.passes[0], [](std::string_view, ExprValue &o) { o = ExprValue::from_double(0.75); return true; }),
		"the per-frame condition follows the setting");
	ResolvedManifest r2;
	resolve_manifest(m, "src", 1920, 1080, [](const std::string &, std::string &) { return false; }, r2, err);
	check(r2.compile_key != r.compile_key, "changed definitions change the compile key (the kernels are rebuilt)");
	{
		std::string typo = good;
		typo.replace(typo.find("Condition = Gain > 0.5"), 22, "Condition = Gain > 0.5 && Gian > 0");
		write(dir / "typo.compute.ini", typo);
		Manifest mt;
		ResolvedManifest rt;
		const bool loaded = load_manifest(dir / "typo.compute.ini", mt, err);
		check(loaded && !resolve_manifest(mt, "src", 1920, 1080, [](const std::string &, std::string &) { return false; }, rt, err) &&
			err.find("'Gian'") != std::string::npos, ("a per-frame condition naming neither a macro nor a setting is refused -> " + err).c_str());
	}

	struct BadCase { const char *what; std::string text; const char *expect; };
	const BadCase bad[] = {
		{ "a texture without Register", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\n[Texture.A]\nWidth=1\n[Pass.P]\nKernel=K\nUAV0=A\n", "Register is required" },
		{ "two textures on one register", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\n[Texture.A]\nRegister=3\n[Texture.B]\nRegister=3\n[Pass.P]\nKernel=K\nUAV0=A\n", "used twice" },
		{ "an output that is a history texture", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\n[Texture.A]\nRegister=3\n[Texture.B]\nRegister=4\nHistoryOf=A\n[Pass.P]\nKernel=K\nUAV0=B\n", "cannot be written" },
		{ "a gap in the outputs", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\n[Texture.A]\nRegister=3\n[Pass.P]\nKernel=K\nUAV1=A\n", "UAV0 is missing" },
		{ "an unknown key", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\nColour=1\n", "unknown key" },
		{ "IndirectBuffer", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\n[Texture.A]\nRegister=3\n[Pass.P]\nKernel=K\nUAV0=A\nIndirectBuffer=B\n", "not supported" },
		{ "an unknown format", "[Shader]\nTargetFX=T.fx\nComputeFile=T.hlsl\nEnableMacro=X\n[Texture.A]\nRegister=3\nFormat=BC7\n[Pass.P]\nKernel=K\nUAV0=A\n", "unknown Format" },
	};
	for (const BadCase &b : bad)
	{
		write(dir / "bad.compute.ini", b.text);
		Manifest mb;
		const bool loaded = load_manifest(dir / "bad.compute.ini", mb, err);
		check(!loaded && err.find(b.expect) != std::string::npos && err.find("bad.compute.ini") != std::string::npos,
			("refused with file and reason: " + std::string(b.what) + " -> " + err).c_str());
	}

	// ---- DXVK detection
	{
		const std::string dxvk_like = std::string("\x00\x01some data DXVK_HUD more", 26);
		const std::string native = "d3d9 runtime data without the marker DXV K_";
		check(contains_dxvk_marker(reinterpret_cast<const uint8_t *>(dxvk_like.data()), dxvk_like.size()) &&
			!contains_dxvk_marker(reinterpret_cast<const uint8_t *>(native.data()), native.size()) && !contains_dxvk_marker(nullptr, 0),
			"DXVK's marker is found in a library's data, and only there");
		ApiTranslation t9;
		t9.game_api = "Direct3D 9";
		t9.dxvk = true;
		check(describe_api_translation(t9, "Vulkan", true).find("through DXVK") != std::string::npos, "a DXVK game is named as such");
		t9.dxvk = false;
		check(describe_api_translation(t9, "Direct3D 9", false).find("install ReShade for Vulkan") != std::string::npos,
			"a native Direct3D 9 game is told how to get compute");
	}

	// ---- UI profiles
	UIProfile p;
	p.game = "Some Game";
	p.executable = "Some Game.exe";
	p.set.pixel[0x0123456789ABCDEFull] = "Minimap";
	p.set.pixel[0xFEDCBA9876543210ull] = "Bad; label=[x]";
	p.set.vertex[0x42ull] = "";
	p.block_ui_emission = false;
	const std::filesystem::path pp = profile_path(dir, "Some Game.exe");
	check(utf8(pp.filename()) == "Some Game_CRCGI_UI.ini" && utf8(pp.parent_path().filename()) == "CRCGI_UI_Profiles", "profile file name");
	check(save_profile(pp, p, err), "a profile is saved");
	UIProfile q;
	check(load_profile(pp, q, err) && q.set.pixel.size() == 2 && q.set.vertex.size() == 1 && q.set.pixel[0x0123456789ABCDEFull] == "Minimap" &&
		!q.block_ui_emission && q.frame_generation_guard && q.addon_version == kAddonVersion && !q.created.empty(),
		"it reads back the same (hashes, labels, settings, metadata)");
	check(q.set.pixel[0xFEDCBA9876543210ull] == "Bad  label  x", "labels lose the characters the format uses");
	UIProfile other;
	other.set.pixel[0x0123456789ABCDEFull] = "Other name";
	other.set.pixel[0x99ull] = "New";
	other.set.vertex[0x42ull] = "Text";
	const size_t added = merge_profile(q, other);
	check(added == 1 && q.set.pixel[0x0123456789ABCDEFull] == "Minimap" && q.set.vertex[0x42ull] == "Text",
		"merge adds new shaders, keeps existing labels, fills empty ones");
	// fog layers: kept apart from the UI exclusions, saved, read back and merged
	UIProfile f;
	f.set.fog[0x55ull] = "Fog";
	f.set.fog[0x0123456789ABCDEFull] = "also UI";
	f.set.pixel[0x0123456789ABCDEFull] = "UI";
	check(save_profile(dir / "fog.ini", f, err) && load_profile(dir / "fog.ini", q, err) && q.set.fog.size() == 1 && q.set.fog[0x55ull] == "Fog" &&
		q.set.pixel.size() == 1, "fog layers read back; a shader listed as UI and fog is UI");
	UIProfile g;
	g.set.pixel[0x55ull] = "now UI";
	g.set.fog[0x66ull] = "more fog";
	merge_profile(q, g);
	check(q.set.pixel.count(0x55ull) && !q.set.fog.count(0x55ull) && q.set.fog.count(0x66ull), "merging keeps a shader in one list (UI wins)");
	write(dir / "broken.ini", "[ExcludedPixelShaders]\nNOTAHASH = x\n");
	check(!load_profile(dir / "broken.ini", q, err) && err.find("not a shader hash") != std::string::npos, "a malformed hash is refused");

	// ---- paths typed or pasted, optimization presets
	check(clean_path_text("  \"C:\\Games\\a b.ini\"  ") == "C:\\Games\\a b.ini" && clean_path_text("'x.ini'") == "x.ini" &&
		clean_path_text("plain.ini") == "plain.ini" && clean_path_text("\"") == "\"", "pasted paths lose their quotes and spaces");
	check(depth::half_to_float(0x3c00) == 1.0f && depth::half_to_float(0x0001) == 0x1p-24f, "depth readback half decoding");
	check(depth::reversed(1.01f) && !depth::reversed(0.99f), "reversed flag survives a negative top-bottom difference");
	check(!depth::valid(0.2f, 0) && !depth::valid(depth::half_to_float(0x7c00), 1) && depth::valid(1.02f, 0.1f), "flat and invalid depth samples ignored");
	write(dir / "legacy.ini", "[FogPixelShaders]\n0000000000000055 = Layer\n");
	check(load_profile(dir / "legacy.ini", q, err) && q.set.fog.count(0x55ull), "legacy translucent selections retained");
	OptimizationPreset op;
	op.game = "Some: Game";
	op.runtime = kGICheckerboarding | kGroupPasses;
	op.compiled["CRCGI_TILE_GEOFULL"] = "0";
	op.compiled["CRCGI_OCCLUSION_DIVISOR"] = "2";
	const std::filesystem::path opp = optimization_preset_path(dir, op.game);
	check(utf8(opp.parent_path().filename()) == "CRCGI_Optimization_Presets" && utf8(opp.filename()).rfind("Some_ Game_", 0) == 0 &&
		utf8(opp.filename()).find(':') == std::string::npos, "preset file name (game and date, no ':')");
	check(save_optimization_preset(opp, op, err), "a preset is saved");
	check(!load_profile(opp, q, err), "an optimization preset cannot replace an exclusion profile");
	UIProfile empty;
	check(save_profile(dir / "empty.ini", empty, err) && load_profile(dir / "empty.ini", q, err) && q.set.empty(), "intentionally empty exclusion profile round-trips");
	OptimizationPreset oq;
	check(load_optimization_preset(opp, oq, err) && oq.runtime == (kGICheckerboarding | kGroupPasses) && oq.compiled == op.compiled &&
		oq.addon_version == kAddonVersion && oq.game == "Some: Game", "a preset reads back the same");
	write(dir / "partial.ini", "[Compiled]\nCRCGI_OCCLUSION_BLUR_STEP = 2\n");
	check(load_optimization_preset(dir / "partial.ini", oq, err) && !oq.runtime_present, "a partial preset preserves absent runtime switches");
	const auto unicode_path = dir / path_from_utf8("test-نور.ini");
	check(save_optimization_preset(unicode_path, op, err) && save_optimization_preset(unicode_path, op, err) &&
		load_optimization_preset(unicode_path, oq, err) && oq.compiled == op.compiled, "Unicode preset saved and replaced");
	write(dir / "p_bad_name.ini", "[Compiled]\nBUFFER_WIDTH = 1\n");
	check(!load_optimization_preset(dir / "p_bad_name.ini", oq, err) && err.find("CRCGI_") != std::string::npos, "a preset may only set CRCGI_ switches");
	write(dir / "p_bad_value.ini", "[Compiled]\nCRCGI_TILE_FLOW = 1; x\nCRCGI_FUSE_SKY = yes\n");
	check(!load_optimization_preset(dir / "p_bad_value.ini", oq, err), "a preset switch needs a whole number");
	write(dir / "p_bad_runtime.ini", "[Runtime]\nGroupPasses = 2\n");
	check(!load_optimization_preset(dir / "p_bad_runtime.ini", oq, err), "a runtime switch is 0 or 1");
	write(dir / "p_empty.ini", "[Metadata]\nGame = x\n");
	check(!load_optimization_preset(dir / "p_empty.ini", oq, err) && err.find("no [Runtime]") != std::string::npos, "an empty preset is refused");
	write(dir / "p_ui.ini", "[ExcludedPixelShaders]\n0123456789ABCDEF = x\n");
	check(!load_optimization_preset(dir / "p_ui.ini", oq, err), "a UI profile is not taken for a preset");

	std::filesystem::remove_all(dir);
	std::printf("\n%d passed, %d failed\n", g_passed, g_failed);
	return g_failed ? 1 : 0;
}
