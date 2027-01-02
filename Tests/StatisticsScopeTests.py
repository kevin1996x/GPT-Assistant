#!/usr/bin/env python3
"""1.4 scope regression: future modules are absent, not hidden in menus."""
from pathlib import Path
import re
ROOT=Path(__file__).resolve().parents[1]
sources=ROOT/"Sources"
for prefix in ("IPCheck","IPPanel","IPPublicAddress","ResetNotice","ResetReminder","OpenAIService"):
    assert not list(sources.glob(prefix+"*.swift")), "Future source packaged: "+prefix
app=(sources/"RemielleUsage.swift").read_text()
# The AppKit demo tests may seed old future preference keys, but no runtime controller exists.
for name in ("IPPanelController","ResetReminderController","openOptional","statusUtility","configureResetReminder","toggleUpdateInstall"):
    assert name not in app, "Future runtime integration: "+name
options=(sources/"StatisticsOptions.swift").read_text()
assert "case taskUsage,dailyHistory,plusExhaustion,subscriptionDate,resetCredits" in options
assert not re.search(r"\b(?:ipCheck|resetReminder)\b",options)
assert "MacUpdateJob.launch" not in (sources/"UpdateMenu.swift").read_text()
assert "validateManualDownload" in (sources/"UpdateMenu.swift").read_text()
assert "static let pinnedKey=Data([0x04," in (sources/"UpdateRelease.swift").read_text()
print("PASS 1.4 stats-only source scope, stable manual verifier, no future network or install entry")
