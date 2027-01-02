#!/usr/bin/env python3
"""Regression of native update/menu/modal wiring; Swift tests cover decisions."""
from pathlib import Path
app=Path("Sources/RemielleUsage.swift").read_text()
probe=Path("Sources/HeadArea.swift").read_text()
start=app.index("        func observe(){")
end=app.index("    func restartExpiry()",start)
observe=app[start:end]
# A stream with the same window id/owner may stop delivering usable frames.
# The previous target-only guard never recovered unless the target changed.
assert "headObservation.shouldRefreshCapture" in observe, "same-target stalled capture must be reacquired"
assert "RunLoop.main.add(tracking,forMode:.modalPanel)" in observe, "modal alerts cannot suspend safety tracking"
assert "RunLoop.main.add(tracking,forMode:.eventTracking)" in observe, "menu tracking must not starve capture"
assert "hasVerifiedAlpha" in probe and "guard hasVerifiedAlpha" in probe, "new-stream idle must not extend old alpha"
assert "AuxiliaryCardClearance.visibleFrames" in app, "all owned visible auxiliary alerts/windows must be considered"
assert "headLayout.resolve(" in app and "alreadyVisible:panel?.isVisible==true" in app, "actual Card placement must use same-target visible-layout latch"
assert "headLayout.reset();menuOpen=false" in app, "a new card cannot borrow the previous card's placement"
assert "Placement.independent(pet:pet.frame,visible:screen.visibleFrame,auxiliary:auxiliary)" in app, "production independent card uses head-first geometry"
assert "if anchor.windowID != nil || standalone != nil" in app, "standalone card follows real auxiliary geometry without a native capture target"
motion=Path("Sources/MotionPanel.swift").read_text()
assert "IndependentDockPlacement.origin(desired:point,size:bounds.size" in motion, "real independent-drag entry uses Dock-aware placement"
assert "statusIconChanged={ [weak self] in self?.statusToggleIcon() }" in app, "card menu can restore status item"
assert "button.image=logo;button.imagePosition = .imageOnly" in app and "StatusMenuArtwork.template(BubblePainter.lumen)" in app, "real status item uses only a monochrome system template of Lumen art, no text"
refresh=app[app.index("    private func refreshStatusMenu(){"):app.index("    @objc private func statusToggleIcon()")]
assert refresh.index("standalone?.contentView?.menu=")<refresh.index("if !show"), "hidden icon must never lose pet recovery menu"
# Actual AppKit hit testing may identify Finder desktop (very low layer).
# An on-screen snapshot that excludes desktop falsely returns unknown.
dock_probe=app[app.index("    static func dateDockStripClear(expanded:NSRect"):app.index("    // The native Quick Chat canvas")]
assert "CGWindowListCopyWindowInfo([.optionOnScreenOnly],0)" in dock_probe and ".excludeDesktopElements" not in dock_probe
assert "Placement.dateDockHitIsClear(number:number,layer:layers[number],dockLevel:dockLevel)" in dock_probe, "unknown/high/Dock hit must still fail closed"
print("PASS unified modal/menu, stale-capture and auxiliary geometry wiring")
