
-- 功能：人类转职后立刻解封并保留第一职业全部能力、法术、宗派 CLAB、武器熟练度、APR 及法/牧双施法切换按钮
(function()

	-- =========================================================================
	-- [功能开关]
	--   设为 true  : 本补丁同时负责激活/合并转职后的新旧武器熟练度 (Active + Original)
	--   设为 false : 屏蔽下方所有转职武器熟练度激活代码 (配合其他熟练度 MOD 使用)
	-- =========================================================================
	local ENABLE_PROFICIENCY_PATCH = true

	local function findPattern(startAddr, endAddr, pattern)
		for addr = startAddr, endAddr do
			local ok = true
			for i = 1, #pattern do
				if EEex_ReadU8(addr + i - 1) ~= pattern[i] then
					ok = false
					break
				end
			end
			if ok then
				return addr
			end
		end
		return nil
	end

	-- 1. 获取基准坐标，定位 Patch #1 并反推本次运行时的真实 ImageBase (对抗 ASLR)
	local ofTypeAddr = EEex_Label("CAIObjectType::OfType")
	if not ofTypeAddr then
		EEex_Error("M_LZDCEasy: 无法获取 CAIObjectType::OfType 地址")
		return
	end

	local pattern1 = {
		0x44, 0x3B, 0xF0,
		0x0F, 0x86, 0x3B, 0x01, 0x00, 0x00,
		0xBB, 0x01, 0x00, 0x00, 0x00,
	}
	local match1 = findPattern(ofTypeAddr - 0x220, ofTypeAddr - 0x100, pattern1)
	if not match1 then
		EEex_Error("M_LZDCEasy: 补丁 #1 特征码未匹配（请确认游戏版本为 BG2EE 2.6.6.0）")
		return
	end

	local imageBase = match1 - 0x11e12d

	-- 2. 核心解封补丁列表
	local bytePatches = {
		{
			name = "Patch1_HasActiveClass (0x14011e130)",
			rva = 0x11e12d,
			expected = pattern1,
			offset = 3,
			bytes = { 0x90, 0x90, 0x90, 0x90, 0x90, 0x90 }, -- 6x NOP 跳过原职业封印比较
		},
		{
			name = "Patch2_KeepKitCLAB (0x1402ac3b6)",
			rva = 0x2ac3ad,
			expected = {
				0x89, 0x44, 0x24, 0x66,
				0x66, 0x89, 0x44, 0x24, 0x6A,
				0xE8, 0xB5, 0xDF, 0x0B, 0x00,
				0x85, 0xF6,
				0x75, 0x10,
			},
			offset = 9,
			bytes = { 0x90, 0x90, 0x90, 0x90, 0x90 }, -- 5x NOP 阻止转职时摘除宗派 CLAB 能力
		},
		{
			name = "Patch3_PreventDoubleCLABOnLevelUp (0x1402b693b)",
			rva = 0x2b6934,
			expected = {
				0x83, 0xBB, 0xCC, 0x09, 0x00, 0x00, 0x00,
				0x0F, 0x84, 0x92, 0x00, 0x00, 0x00,
			},
			offset = 7,
			bytes = { 0xE9, 0x93, 0x00, 0x00, 0x00, 0x90 }, -- jmp 跳过升级解封时的二次 CLAB 发放
		},
		{
			name = "Patch4_ActionbarDualSpellToggle (0x1402641e9)",
			rva = 0x2641e8,
			expected = {
				0xBA, 0x67, 0x00, 0x00, 0x00,
				0x3B, 0xD8,
				0xB9, 0x71, 0x00, 0x00, 0x00,
				0x0F, 0x47, 0xD1,
			},
			offset = 1,
			bytes = { 0x71 }, -- 0x67 -> 0x71：点施法按钮直接开启法/牧切换按钮
		},
		{
			name = "Patch5_QuickSpellDualToggle (0x1402652a8)",
			rva = 0x2652a7,
			expected = {
				0xBA, 0x66, 0x00, 0x00, 0x00,
				0x3B, 0xD8,
				0xB9, 0x72, 0x00, 0x00, 0x00,
				0x0F, 0x47, 0xD1,
			},
			offset = 1,
			bytes = { 0x72 }, -- 0x66 -> 0x72：右键配置快捷法术槽同样开启法/牧切换按钮
		},
	}
	-- [可选模块开始：转职武器熟练度激活与合并]
	local profHookCallAddr = nil
	if ENABLE_PROFICIENCY_PATCH then
		table.insert(bytePatches, {
			name = "Prof_ClearTempHighBits (0x1403b7ef1)",
			rva = 0x3b7eea,
			expected = {
				0x89, 0x7C, 0x24, 0x20,
				0x41, 0x83, 0xE6, 0xF8,
				0xBA, 0xE9, 0x00, 0x00, 0x00,
				0x44, 0x0B, 0xF1,
			},
			offset = 7,
			bytes = { 0x00 }, -- 将 AND R14D, -8 改为 AND R14D, 0，先由低 3 位写入合并后的最大值
		})

		table.insert(bytePatches, {
			name = "Prof_ReloadStatsAfterNewEffect (0x1403b7f6f)",
			rva = 0x3b7f69,
			expected = {
				0xFF, 0x90, 0xE8, 0x00, 0x00, 0x00,
				0xEB, 0x17,
				0xBA, 0x01, 0x00, 0x00, 0x00,
			},
			offset = 6,
			bytes = { 0x90, 0x90 }, -- 2x NOP 防止新建 0xe9 效果时跳过属性重载导致后续覆盖
		})

		local hookPattern = {
			0x49, 0x0F, 0x44, 0xCC,
			0x48, 0x03, 0xCE,
			0xE8, 0x12, 0x9B, 0xD9, 0xFF,
			0x8B, 0xD8,
		}
		local hookBaseGuess = imageBase + 0x3b7e92
		local hookMatch = findPattern(hookBaseGuess - 0x20, hookBaseGuess + 0x20, hookPattern)
		if not hookMatch then
			EEex_Error("M_LZDCEasy: JIT Hook 特征码未匹配 -> ProfMerge_Hook")
			return
		end
		profHookCallAddr = hookMatch + 7
	end
	-- [可选模块结束：转职武器熟练度激活与合并]
	-- 3. 统一预校验所有特征码，任何一项失败立即中止
	local resolved = {}
	for _, p in ipairs(bytePatches) do
		local baseGuess = imageBase + p.rva
		local matchAddr = findPattern(baseGuess - 0x20, baseGuess + 0x20, p.expected)
		if not matchAddr then
			EEex_Error("M_LZDCEasy: 特征码校验失败 -> " .. p.name)
			return
		end
		table.insert(resolved, {
			name = p.name,
			patchAddr = matchAddr + p.offset,
			bytes = p.bytes,
		})
	end

	-- 4. 全部校验通过，统一解除保护并写入内存补丁
	EEex_DisableCodeProtection()

	for _, r in ipairs(resolved) do
		for i = 1, #r.bytes do
			EEex_WriteU8(r.patchAddr + i - 1, r.bytes[i])
		end
		print("[M_LZDCEasy] 已应用 " .. r.name .. " @ " .. tostring(r.patchAddr))
	end

	-- 5. [属于上方武器熟练度可选模块] 安装 JIT Hook：合并新旧星数 max(EBP, (EAX >> 3) & 7)
	if ENABLE_PROFICIENCY_PATCH and profHookCallAddr then
		EEex_HookAfterCallWithLabels(profHookCallAddr, {
			{"hook_integrity_watchdog_ignore_registers", {
				EEex_HookIntegrityWatchdogRegister.RAX,
				EEex_HookIntegrityWatchdogRegister.RCX,
			}}},
			{[[
				mov ecx, eax
				shr ecx, 3
				and ecx, 7
				cmp ecx, ebp
				jge done
				mov ecx, ebp
				shl ecx, 3
				and eax, 0xffffffc7
				or eax, ecx
				done:
			]]}
		)
		print("[M_LZDCEasy] 已安装 ProfMerge JIT Hook @ " .. tostring(profHookCallAddr))
	end

	EEex_EnableCodeProtection()

end)()
