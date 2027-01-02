#!/usr/bin/env python3
"""Cloud smoke test of the visible scope labels and native selectable/resizable UI wiring."""
from pathlib import Path
r=Path(__file__).resolve().parents[1]
accounting=(r/'Sources/TokenDetailAccounting.swift').read_text()
panel=(r/'Sources/TokenDetailPanel.swift').read_text()
assert '["会话与任务","今天","近7天","近30天"]' in accounting, "The two existing top-level task/session segments must be merged"
assert "sessionPicker" in panel and "taskPicker" in panel, "Separate session and task selection controls missing"
assert "allowsColumnResizing=true" in panel, "User-adjustable list column widths missing"
assert "tableViewColumnDidResize" in panel, "Width retention missing"
chart=(r/"Sources/TokenChart.swift").read_text()
assert "未触底不纳入" in chart and "— 不代表 0" in chart and "仅供参考" in accounting, "Clear Plus and general reference caveats missing"
utility=(r/"Sources/PublicUtility.swift").read_text()
assert "ResetManualConsent" in utility and "重置公告查询授权" in (r/"Sources/RemielleUsage.swift").read_text(), "Remembered, revocable manual reset consent missing"
app=(r/"Sources/RemielleUsage.swift").read_text()
assert "func allowed(_ prefs:UserDefaults)->Bool {StatisticsOptions.isExplicitlyEnabled(prefs.object(forKey:rawValue))}" in app, "Legacy privacy settings must reject implicit numeric/string Bool coercion"
reset=(r/"Sources/ResetReminderController.swift").read_text()
assert "queryPermitted(manual:manual,token:token)" in reset and reset.index("queryPermitted(manual:manual,token:token)") < reset.index("ResetNoticeClient.fetch()"), "Queued query permission must be rechecked before transport"
assert "if selecting && !force && result != nil && !next.isEmpty" in panel and panel.index("if selecting && !force && result != nil && !next.isEmpty") < panel.index('summary?.stringValue="本机已观察："+number'), "Defer a whole visible snapshot, not only rows"
assert all(x in panel for x in ("会话标题","缓存命中率","输出速度 (tok/s)","工具调用次数")), "Six requested columns missing"
assert "UtilityWindowPresentation.configureFloating" in panel and "configureFloating" in chart, "Utility windows must be floating without activating"
assert "SubscriptionDateCardPreference" in app and "addingSubscriptionDate" in app, "Billing date display not wired"
print("PASS unified visible scope and native selector/column wiring")
