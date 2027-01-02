#!/usr/bin/env python3
"""1.5 scope regression: public tools remain independent of local account statistics."""
from pathlib import Path
import re
ROOT=Path(__file__).resolve().parents[1]
sources=ROOT/"Sources"
for prefix in ("IPCheck","IPPanel","IPPublicAddress","ResetNotice","ResetReminder","OpenAIService"):
    assert list(sources.glob(prefix+"*.swift")), "Missing public tool: "+prefix
app=(sources/"RemielleUsage.swift").read_text()
for name in ("IPPanelController","ResetReminderController","OpenAIServicePanel","configurePublicUtilities"):
    assert name in app, "Missing public tool runtime integration: "+name
assert 'publicTool' in app and 'publicReminder' in app
assert 'toggleUpdateInstall' not in app
options=(sources/"StatisticsOptions.swift").read_text()
assert "case taskUsage,dailyHistory,plusExhaustion,subscriptionDate,resetCredits" in options
assert not re.search(r"\b(?:ipCheck|resetReminder)\b",options)
assert "MacUpdateJob.launch" not in (sources/"UpdateMenu.swift").read_text()
assert "validateManualDownload" in (sources/"UpdateMenu.swift").read_text()
assert "static let pinnedKey=Data([0x04," in (sources/"UpdateRelease.swift").read_text()
print("PASS 1.5 public tool scope remains separate from statistics and stable manual updater")
