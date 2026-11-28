#!/usr/bin/env python3
"""Exercise the shell's real grouping, motion and async-read code in Qt."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unittest

from test_drawer_motion import qml_block

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / 'shell/shell.qml').read_text()


def run_qml(body):
    with tempfile.TemporaryDirectory(prefix='aether-shell-state-') as directory:
        path = Path(directory) / 'shell.qml'
        path.write_text('import QtQuick\nimport Quickshell\nimport Quickshell.Io\nShellRoot {\nid: root\n' + body + '\n}')
        result = subprocess.run(['qs', '-p', str(path), '--no-color'],
                                env=dict(os.environ, QT_QPA_PLATFORM='offscreen'),
                                capture_output=True, text=True, timeout=12)
    output = result.stdout + result.stderr
    if result.returncode:
        raise AssertionError(output)
    match = re.search(r'SHELL_CHECK (\{[^\n]+\})', output)
    if not match:
        raise AssertionError(output)
    return json.loads(match[1])


class ShellState(unittest.TestCase):
    def test_service_rows_preserve_auth_hierarchy_and_pair_unknown_or_free_peers(self):
        cases = [(['oauth', 'oauth'], [2]), (['oauth'] * 3, [2, 1]),
                 (['oauth', 'oauth', 'api_key'], [2, 1]),
                 (['oauth', 'api_key', 'api_key'], [1, 2]),
                 (['oauth', 'api_key'], [2])]
        inputs = [(service, kinds, sizes) for service in ['Codex', 'Claude Code', 'Pi', 'OpenCode']
                  for kinds, sizes in cases]
        inputs += [('Codex', ['oauth', 'unknown'], [2]),
                   ('OpenCode', ['api_key', 'free'], [2])]
        functions = '\n'.join(qml_block(SOURCE, 'function ' + name + '(')
                              for name in ['authTier', 'accountRows', 'overviewGroups'])
        result = run_qml('''
property var accounts: []
function accountUsage(account) { return {available:false} }
function hasUsageData(usage) { return usage.available }
''' + functions + '''
Timer { interval:1; running:true; onTriggered: {
    let results=[]
    for(let test of ''' + json.dumps(inputs) + ''') {
        root.accounts=test[1].map((authKind,index)=>({id:String(index),name:String(index),provider:test[0],authKind:authKind,windows:[]}))
        let groups=root.overviewGroups()
        results.push({service:groups[0].provider,sizes:groups[0].rows.map(row=>row.length),ids:groups[0].rows.reduce((all,row)=>all.concat(row.map(item=>item.account.id)),[])})
    }
    console.log("SHELL_CHECK "+JSON.stringify({results:results}))
    Qt.quit()
}}
''')
        for (service, kinds, sizes), actual in zip(inputs, result['results'], strict=True):
            self.assertEqual(actual['service'], service)
            self.assertEqual(actual['sizes'], sizes, (service, kinds))
            self.assertEqual(actual['ids'], [str(i) for i in range(len(kinds))])

    def test_menu_uses_monitor_timing_in_both_directions_and_reduced_motion(self):
        component = qml_block(SOURCE, 'component MotionValue: Item').replace(
            'id: motion', 'id: motion; property int measuredDuration: tween.duration', 1)
        functions = '\n'.join(qml_block(SOURCE, 'function ' + name + '(')
                              for name in ['motionDuration', 'dataDuration'])
        clocks = '\n'.join(qml_block(SOURCE, marker) for marker in
                           ['MotionValue { id: drawerSpring;', 'MotionValue { id: settingsSpring;'])
        result = run_qml('''
property bool opened: false
property bool settingsOpen: false
property int step: 0
property var readings: ({})
QtObject { id:prefs; property string motionStyle:"smooth"; property int motionMs:360; property int dataMotionMs:450 }
''' + functions + component + clocks + '''
Timer {
    interval:40; running:true; repeat:true
    onTriggered: {
        if(root.step===0) {root.opened=true;root.settingsOpen=true}
        else if(root.step===1) {
            root.readings.monitorOpen=drawerSpring.measuredDuration
            root.readings.menuOpen=settingsSpring.measuredDuration
            drawerSpring.jump(1);settingsSpring.jump(1)
            root.opened=false;root.settingsOpen=false
        } else if(root.step===2) {
            root.readings.monitorClose=drawerSpring.measuredDuration
            root.readings.menuClose=settingsSpring.measuredDuration
            drawerSpring.jump(.63);settingsSpring.jump(.63)
        } else if(root.step===3) {
            root.readings.monitorPartial=drawerSpring.measuredDuration
            root.readings.menuPartial=settingsSpring.measuredDuration
            prefs.motionStyle="reduced"
        } else {
            root.readings.menuReduced=settingsSpring.value
            console.log("SHELL_CHECK "+JSON.stringify(root.readings));Qt.quit()
        }
        root.step++
    }
}
''')
        self.assertEqual(result['menuOpen'], result['monitorOpen'])
        self.assertEqual(result['menuClose'], result['menuOpen'])
        self.assertEqual(result['menuPartial'], result['monitorPartial'])
        self.assertLess(result['menuPartial'], result['menuClose'])
        self.assertEqual(result['menuReduced'], 0)

    def test_page_motion_starts_when_menu_content_is_revealed(self):
        functions = '\n'.join(qml_block(SOURCE, 'function ' + name + '(')
                              for name in ['motionDuration', 'dataDuration', 'unit', 'quintic'])
        component = qml_block(SOURCE, 'component MotionValue: Item')
        clocks = '\n'.join(qml_block(SOURCE, marker) for marker in
                           ['MotionValue { id: settingsSpring;', 'MotionValue { id: pageSpring;'])
        result = run_qml('''
property bool settingsOpen:false
property real settingsContentReveal:quintic((settingsSpring.value-.44)/.30)
property int ticks:0
property var readings:({covered:true,visibleMotion:false})
QtObject { id:prefs; property string motionStyle:"smooth"; property int motionMs:180; property int dataMotionMs:200 }
''' + functions + component + clocks + '''
Component.onCompleted: settingsOpen=true
Timer { interval:10; running:true; repeat:true; onTriggered: {
    root.ticks++
    if(settingsSpring.value<.44 && pageSpring.value>0) root.readings.covered=false
    if(root.settingsContentReveal>.05 && pageSpring.value>0 && pageSpring.value<.95) root.readings.visibleMotion=true
    if(root.ticks===65) {prefs.motionStyle="reduced";pageSpring.jump(0)}
    if(root.ticks===67) {
        root.readings.reduced=pageSpring.value
        console.log("SHELL_CHECK "+JSON.stringify(root.readings));Qt.quit()
    }
}}
''')
        self.assertTrue(result['covered'])
        self.assertTrue(result['visibleMotion'])
        self.assertEqual(result['reduced'], 1)

    def test_real_process_loading_and_failure_keep_the_last_successful_reading(self):
        backend = 'import json,sys,time;time.sleep(0.15);sys.exit(1) if sys.argv[1]!="7" else print(json.dumps({"samples":[{"id":"recorded"}],"clients":[],"openCode":{"status":"ok"}}))'
        process = qml_block(SOURCE, 'Process {\n        id: analyticsReader')
        process = process.replace('[Quickshell.env("HOME") + "/.local/bin/aether", "analytics", requestedPeriod]',
                                  '[' + ','.join(json.dumps(v) for v in [sys.executable, '-c', backend]) + ',requestedPeriod]')
        refresh = '\n'.join(qml_block(SOURCE, 'function '+name+'(') for name in ['refreshAnalytics','applyAnalytics'])
        result = run_qml('''
property string analyticsPeriod:"7"
property var analyticsCache:({})
property var analyticsSamples:[]
property var openCodeAnalytics:({})
property var clientUsage:[]
property bool usageReady:false
property double analyticsUpdatedAt:0
property string analyticsStatus:""
property string analyticsError:""
property int phase:0
property int ticks:0
property var readings:({loading:false,kept:false})
''' + process + refresh + '''
Component.onCompleted: root.refreshAnalytics()
Timer {
    interval:10; running:true; repeat:true
    onTriggered: {
        root.ticks++
        if(analyticsReader.running) {
            root.readings.loading=true
            if(root.phase===1) root.readings.kept=root.analyticsSamples.length===1
        } else if(root.usageReady && root.phase===0) {
            if(root.analyticsSamples.length!==1) throw new Error("Successful usage did not arrive")
            root.phase=1;root.analyticsPeriod="8";root.refreshAnalytics()
        } else if(root.usageReady && root.phase===1) {
            root.readings.errorStopped=!!root.analyticsError && !analyticsReader.running
            root.readings.finalSamples=root.analyticsSamples.length
            console.log("SHELL_CHECK "+JSON.stringify(root.readings));Qt.quit()
        }
        if(root.ticks>400) throw new Error("Read did not settle")
    }
}
''')
        self.assertTrue(result['loading'])
        self.assertTrue(result['kept'])
        self.assertTrue(result['errorStopped'])
        self.assertEqual(result['finalSamples'], 1)

    def test_settings_pages_fade_out_before_swapping_and_accept_rapid_navigation(self):
        blocks = '\n'.join(qml_block(SOURCE, marker) for marker in [
            'function commitSettingsPage(', 'function settleSettingsPage(',
            'onSettingsTabChanged:', 'SequentialAnimation {\n        id: pageChange',
            'Connections { target: prefs; function onMotionStyleChanged()'])
        result = run_qml('''
property string settingsTab:"Overview"
property string displayedSettingsTab:"Overview"
property real pageSwapOpacity:1
property real pageSwapOffset:0
property bool settingsOpen:true
property real settingsContentReveal:1
property int ticks:0
property int phase:0
property var readings:({exit:false,entrance:false})
QtObject {id:prefs;property string motionStyle:"smooth"}
QtObject {id:pageScroll;property real contentY:0;property real originY:0;function cancelFlick(){}}
QtObject {id:pageSpring;function jump(value){}}
QtObject {id:pageDataClock;function jump(value){}}
function motionDuration(factor){return prefs.motionStyle==="reduced" ? 0 : Math.round(240*factor)}
'''+blocks+'''
Timer {interval:10;running:true;repeat:true;onTriggered:{
    root.ticks++
    if(root.phase===0) {root.settingsTab="Analytics";root.phase=1}
    else if(root.phase===1) {
        if(root.displayedSettingsTab==="Overview" && root.pageSwapOpacity>0 && root.pageSwapOpacity<1) root.readings.exit=true
        if(root.displayedSettingsTab==="Analytics" && root.pageSwapOpacity>0 && root.pageSwapOpacity<1) {
            root.readings.entrance=true
            root.settingsTab="Appearance";root.settingsTab="Providers";root.phase=2
        }
    } else if(root.phase===2 && root.displayedSettingsTab==="Providers") {
        prefs.motionStyle="reduced";root.settingsTab="Behaviour"
        root.readings.latest=root.displayedSettingsTab==="Behaviour"
        root.readings.reduced=root.pageSwapOpacity===1 && root.pageSwapOffset===0
        console.log("SHELL_CHECK "+JSON.stringify(root.readings));Qt.quit()
    }
    if(root.ticks>150) throw new Error("Page change did not settle")
}}
''')
        for name in ['exit','entrance','latest','reduced']:
            self.assertTrue(result[name], name)

    def test_model_colors_inherit_the_client_color_and_codex_changes_with_contrast(self):
        functions = '\n'.join(qml_block(SOURCE, 'function '+name+'(') for name in ['providerColor','analyticsModelColor'])
        result = run_qml('''
property bool lightTheme:false
property color muted:"gray"
property color weeklyColor:"gray"
property var analyticsAllModels:[{client:"Codex",providerID:"openai",modelID:"one"},{client:"Codex",providerID:"openai",modelID:"two"},{client:"Claude Code",providerID:"anthropic",modelID:"one"}]
function logo(name){return name==="Claude Code" ? "claude" : name.toLowerCase()}
'''+functions+'''
Timer {interval:1;running:true;onTriggered:{
    let one=root.analyticsModelColor(JSON.stringify(["Codex","openai","one"]),"Codex")
    let two=root.analyticsModelColor(JSON.stringify(["Codex","openai","two"]),"Codex")
    let claude=root.analyticsModelColor(JSON.stringify(["Claude Code","anthropic","one"]),"Claude Code")
    let readings={dark:root.providerColor("Codex"),gray:one.r===one.g && one.g===one.b,distinct:one!==two,claudeHue:claude.hslHue,baseHue:Qt.darker(root.providerColor("Claude Code"),1).hslHue}
    root.lightTheme=true;readings.light=root.providerColor("Codex")
    console.log("SHELL_CHECK "+JSON.stringify(readings));Qt.quit()
}}
''')
        self.assertEqual(result['dark'], '#ffffff')
        self.assertEqual(result['light'], '#111111')
        self.assertTrue(result['gray'])
        self.assertTrue(result['distinct'])
        self.assertAlmostEqual(result['claudeHue'], result['baseHue'], places=4)

    def test_period_cache_rejects_late_results_and_refreshes_without_blanking(self):
        backend = 'import json,sys,time;time.sleep(.12);print(json.dumps({"samples":[{"id":sys.argv[1]}]}))'
        process = qml_block(SOURCE, 'Process {\n        id: analyticsReader')
        process = process.replace('[Quickshell.env("HOME") + "/.local/bin/aether", "analytics", requestedPeriod]',
                                  '[' + ','.join(json.dumps(v) for v in [sys.executable, '-c', backend]) + ',requestedPeriod]')
        functions = '\n'.join(qml_block(SOURCE, 'function '+name+'(') for name in ['refreshAnalytics','applyAnalytics'])
        period = qml_block(SOURCE, 'onAnalyticsPeriodChanged:')
        result = run_qml('''
property string analyticsPeriod:"7"
property var analyticsCache:({})
property var analyticsSamples:[]
property var openCodeAnalytics:({})
property var clientUsage:[]
property bool usageReady:false
property double analyticsUpdatedAt:0
property string analyticsError:""
property int phase:0
property int ticks:0
property double previousUpdate:0
property var readings:({noLateResult:true,keptWhileRefreshing:true})
''' + process + functions + period + '''
Component.onCompleted: root.refreshAnalytics()
Timer {interval:10;running:true;repeat:true;onTriggered:{
    root.ticks++
    if(root.phase===0 && analyticsReader.running) {root.phase=1;root.analyticsPeriod="30"}
    else if(root.phase===1) {
        if(root.analyticsSamples.some(row=>row.id!=="30")) root.readings.noLateResult=false
        if(root.usageReady && !analyticsReader.running) {
            root.readings.cachedBoth=!!root.analyticsCache["7"] && !!root.analyticsCache["30"]
            root.analyticsPeriod="7"
            root.readings.immediate=root.usageReady && root.analyticsSamples[0].id==="7" && !analyticsReader.running
            root.previousUpdate=root.analyticsUpdatedAt;root.phase=2;root.refreshAnalytics(true)
            root.readings.forced=analyticsReader.running
        }
    } else if(root.phase===2) {
        root.readings.keptWhileRefreshing=root.readings.keptWhileRefreshing && root.usageReady && root.analyticsSamples[0].id==="7"
        if(!analyticsReader.running) {
            root.readings.updated=root.analyticsUpdatedAt>root.previousUpdate
            console.log("SHELL_CHECK "+JSON.stringify(root.readings));Qt.quit()
        }
    }
    if(root.ticks>400) throw new Error("Read did not settle")
}}
''')
        for name in ['noLateResult','cachedBoth','immediate','forced','keptWhileRefreshing','updated']:
            self.assertTrue(result[name], name)

    def test_provider_and_model_charts_keep_known_costs_and_filter_usage(self):
        functions = '\n'.join(qml_block(SOURCE, marker) if '{' in SOURCE[SOURCE.index(marker):].splitlines()[0] or marker.startswith('function') else SOURCE[SOURCE.index(marker):].splitlines()[0] for marker in [
            'function usageSum(', 'function analyticsSeries(', 'function analyticsCostText(',
            'property var analyticsModelPlot:', 'property var analyticsPlot:', 'property var analyticsVendors:',
            'property var analyticsAllModels:', 'property var analyticsModels:',
            'property var analyticsComposition:'])
        result = run_qml('''
property string analyticsPeriod:"7"
property string analyticsMetric:"tokens"
property string analyticsClient:"all"
property string analyticsVendor:"all"
property var analyticsAllSamples:[]
property var analyticsScopedSamples:analyticsAllSamples.filter(row=>(analyticsClient==="all" || row.client===analyticsClient) && (analyticsVendor==="all" || row.providerID===analyticsVendor))
property double analyticsUpdatedAt:Date.now()
property var hiddenProviders:[]
property var openCodeAnalytics:({})
property var openCodeModels:[]
property var analyticsUsageTotals:({inputTokens:100,outputTokens:10,cachedInputTokens:30,cacheWriteInputTokens:20,totalTokens:115})
property color muted:"gray"
function providerColor(name) {return name==="Codex" ? "red" : "blue"}
function analyticsModelColor(id) {return "green"}
function costText(value) {return "$"+value.toFixed(2)}
''' + functions + '''
Timer {interval:1;running:true;onTriggered:{
    let time=Math.floor(Date.now()/1000/86400)*86400
    let samples=[]
    for(let i=1;i<=7;i++) samples.push({time:time,client:i===7 ? "Pi" : "Codex",providerID:i===7 ? "custom" : "openai",modelID:"model-"+i,totalTokens:i,steps:1,costUsd:i===1 ? null : i,costComplete:i!==1})
    root.analyticsAllSamples=samples
    let stack=root.analyticsModelPlot
    let sum=series=>series.reduce((sum,item)=>sum+item.points.reduce((sum,point)=>sum+point.value,0),0)
    let readings={series:stack.length,total:sum(stack),other:sum(stack.filter(series=>series.id==="other")),clients:root.analyticsPlot.length,colors:root.analyticsPlot[0].color!==root.analyticsPlot[1].color,composition:root.analyticsComposition.reduce((sum,part)=>sum+part.value,0)}
    root.analyticsMetric="cost"
    readings.knownCost=sum(root.analyticsModelPlot)
    readings.unknown=root.analyticsCostText(null,false)
    readings.free=root.analyticsCostText(0,true)
    root.analyticsClient="Pi"
    readings.piCost=sum(root.analyticsPlot)
    readings.piModels=root.analyticsModels.map(model=>model.modelID)
    root.analyticsClient="Codex";root.analyticsVendor="custom"
    readings.filtered=sum(root.analyticsPlot)
    readings.filteredModels=root.analyticsModels.length
    console.log("SHELL_CHECK "+JSON.stringify(readings));Qt.quit()
}}
''')
        self.assertEqual(result['series'], 6)
        self.assertEqual(result['total'], 28)
        self.assertEqual(result['other'], 3)
        self.assertEqual(result['clients'], 2)
        self.assertTrue(result['colors'])
        self.assertEqual(result['composition'], 115)
        self.assertEqual(result['knownCost'], 27)
        self.assertEqual(result['unknown'], '-')
        self.assertEqual(result['free'], '$0.00')
        self.assertEqual(result['piCost'], 7)
        self.assertEqual(result['piModels'], ['model-7'])
        self.assertEqual(result['filtered'], 0)
        self.assertEqual(result['filteredModels'], 0)


if __name__ == '__main__':
    unittest.main()
