#!/usr/bin/env python3
"""Verify cost provenance and account scope with the shell's actual QML logic."""
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from test_shell_state import SOURCE, qml_block, run_qml


class CostDisplay(unittest.TestCase):
    def test_motion_retarget_is_cancelled_when_a_transient_item_is_removed(self):
        motion = qml_block(SOURCE, 'component MotionValue: Item')
        functions = '\n'.join(qml_block(SOURCE, 'function ' + name + '(') for name in [
            'motionDuration', 'dataDuration'])
        qml = '''import QtQuick
import Quickshell
ShellRoot {
    id: root
    property var readings: ({})
    QtObject { id: prefs; property string motionStyle: "smooth"; property int motionMs: 240; property int dataMotionMs: 450 }
''' + functions + motion + '''
    Component { id: transientMotion; MotionValue { targetValue: 1; dataMotion: true } }
    Loader { id: transient; sourceComponent: transientMotion }
    Component.onCompleted: Qt.callLater(function() {
        transient.item.targetValue = 2
        transient.active = false
    })
    Timer { interval: 80; running: true; onTriggered: { console.log("SHELL_CHECK {\\"settled\\":true}"); Qt.quit() } }
}
'''
        with tempfile.TemporaryDirectory(prefix='aether-motion-lifecycle-') as directory:
            path = Path(directory) / 'shell.qml'
            path.write_text(qml)
            result = subprocess.run(['qs', '-p', str(path), '--no-color'],
                                    env=dict(os.environ, QT_QPA_PLATFORM='offscreen'),
                                    capture_output=True, text=True, timeout=12)
        output = result.stdout + result.stderr
        self.assertEqual(result.returncode, 0, output)
        self.assertRegex(output, r'SHELL_CHECK \{"settled":true\}')
        self.assertNotIn("Cannot call method 'dataDuration' of undefined", output)

    def test_usage_value_wave_runs_on_monitor_and_every_settings_page(self):
        component = qml_block(SOURCE, 'component AnimatedUsageValue: Item')
        motion = qml_block(SOURCE, 'component MotionValue: Item')
        functions = '\n'.join(qml_block(SOURCE, 'function ' + name + '(') for name in [
            'motionDuration', 'dataDuration', 'smooth', 'unit', 'countText',
            'analyticsCostText'])
        result = run_qml('''
property bool opened:true
property bool settingsOpen:false
property string displayedSettingsTab:"Overview"
property string analyticsMetric:"tokens"
property string sans:"Sans"
property color foreground:"white"
property bool readDone:false
property bool hasValue:false
QtObject { id:prefs; property string motionStyle:"smooth"; property int motionMs:240; property int dataMotionMs:450 }
function pageDataProgress(order){return 1}
''' + functions + motion + component + '''
component MText: Text { font.family: root.sans; color: root.foreground }
AnimatedUsageValue { id:metric; amount:1234; available:root.hasValue; loading:!root.readDone; label:"Tokens" }
Timer { interval:40; repeat:true; running:true; property int step:0; property real firstPhase:0; property real overviewStart:0; property real analyticsStart:0; onTriggered:{
    step++
    if(step===1) firstPhase=metric.phase
    else if(step===5) { root.readings.monitor=Math.abs(metric.phase-firstPhase)>0.1; root.opened=false; root.settingsOpen=true }
    else if(step===6) overviewStart=metric.phase
    else if(step===10) { root.readings.overview=Math.abs(metric.phase-overviewStart)>0.1; root.displayedSettingsTab="Analytics" }
    else if(step===11) analyticsStart=metric.phase
    else if(step===15) { root.readings.analytics=Math.abs(metric.phase-analyticsStart)>0.1; root.readDone=true; root.hasValue=false }
    else if(step===20) { root.readings.emptyDash=metric.displayedValue==="-" && metric.numberProgress>0.1; root.hasValue=true }
    else if(step===25) { root.readings.dataNumber=metric.displayedValue!=="-" && metric.numberProgress>0.5; console.log("SHELL_CHECK "+JSON.stringify(root.readings)); Qt.quit() }
}}
property var readings:({})
''')
        self.assertTrue(result['monitor'])
        self.assertTrue(result['overview'])
        self.assertTrue(result['analytics'])
        self.assertTrue(result['emptyDash'])
        self.assertTrue(result['dataNumber'])

    def test_costs_keep_zero_estimates_unknowns_and_hidden_profile_scope(self):
        functions = '\n'.join(qml_block(SOURCE, 'function ' + name + '(') for name in [
            'logo', 'usageSum', 'codexUsage', 'accountUsage', 'analyticsCostText',
            'costText', 'usageCost', 'usageCostLabel'])
        properties = '\n'.join(qml_block(SOURCE, marker) if '{' in SOURCE[SOURCE.index(marker):].splitlines()[0] else SOURCE[SOURCE.index(marker):].splitlines()[0] for marker in [
            'property var analyticsRows:', 'property var analyticsAllSamples:',
            'property var analyticsUsageClients:', 'property var overviewClients:',
            'property var overviewTotals:', 'property var analyticsAllModels:',
            'property var analyticsModels:', 'property var analyticsUsageTotals:'])
        result = run_qml('''
property var accounts:[{id:"codex",provider:"Codex"},{id:"claude",provider:"Claude Code"}]
property var analyticsSamples:[]
property var clientUsage:[]
property var hiddenAccounts:["hidden"]
property var hiddenProviders:[]
property string analyticsClient:"all"
property string analyticsVendor:"all"
property var openCodeModels:[]
property var openCodeAnalytics:({})
''' + functions + properties + '''
Timer {interval:1; running:true; onTriggered:{
    let codex={id:"codex",provider:"Codex",providerID:"openai",modelID:"priced",totalTokens:10,requestCount:1,knownCostUsd:1.25,estimatedCostUsd:1.25,costComplete:true,costEstimated:true}
    root.analyticsSamples=[codex,{id:"codex",provider:"Codex",providerID:"openai",modelID:"unknown",totalTokens:5,requestCount:1,knownCostUsd:null,costComplete:false,costEstimated:false}]
    let recorded={totalTokens:10,steps:1,costUsd:0,costComplete:true,costEstimated:false}
    let hidden={totalTokens:999,steps:1,costUsd:999,costComplete:true,costEstimated:true}
    root.clientUsage=[{provider:"Claude Code",status:"ok",totals:hidden,estimated:true,accounts:[{id:"claude",status:"ok",totals:recorded},{id:"hidden",status:"ok",totals:hidden}],samples:[Object.assign({id:"claude",providerID:"anthropic",modelID:"free"},recorded),Object.assign({id:"hidden",providerID:"anthropic",modelID:"other"},hidden)]}]
    let profile=root.accountUsage({id:"claude",provider:"Claude Code"})
    let readings={free:root.usageCost(recorded),freeLabel:root.usageCostLabel(recorded),unknown:root.usageCost({costUsd:null}),estimated:root.usageCost(root.codexUsage([codex])),label:root.usageCostLabel(root.codexUsage([codex])),profileLabel:root.usageCostLabel(profile.totals),total:root.overviewTotals.costUsd,complete:root.overviewTotals.costComplete,totalLabel:root.usageCostLabel(root.overviewTotals),display:root.usageCost(root.overviewTotals),models:root.analyticsModels.length,analyticsCost:root.analyticsUsageTotals.costUsd}
    root.analyticsClient="Claude Code"
    readings.filteredCost=root.analyticsUsageTotals.costUsd
    readings.filteredEstimate=root.analyticsUsageTotals.costEstimated
    console.log("SHELL_CHECK "+JSON.stringify(readings)); Qt.quit()
}}
''')
        self.assertEqual(result['free'], '$0.00')
        self.assertEqual(result['freeLabel'], 'Usage cost')
        self.assertEqual(result['unknown'], '-')
        self.assertEqual(result['estimated'], 'Est. $1.25')
        self.assertEqual(result['label'], 'Estimated cost')
        self.assertEqual(result['profileLabel'], 'Usage cost')
        self.assertEqual(result['total'], 1.25)
        self.assertFalse(result['complete'])
        self.assertEqual(result['totalLabel'], 'Known estimated cost')
        self.assertEqual(result['display'], 'Est. $1.25+')
        self.assertEqual(result['models'], 3)
        self.assertEqual(result['analyticsCost'], 1.25)
        self.assertEqual(result['filteredCost'], 0)
        self.assertFalse(result['filteredEstimate'])


if __name__ == '__main__':
    unittest.main()
