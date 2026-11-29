import Quickshell
import Quickshell.Io
import Quickshell.Hyprland
import Quickshell.Wayland
import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import QtQuick.Controls.Basic
import QtCore

ShellRoot {
    id: root
    property var allAccounts: []
    property var clientUsage: []
    property bool usageReady: false
    property bool cacheReady: false
    property string analyticsError: ""
    property var monitorAnalyticsData: ({samples:[],clients:[],openCode:{status:"not_detected",models:[]}})
    property bool monitorAnalyticsReady: false
    property string monitorAnalyticsError: ""
    property bool monitorAnalyticsLoading: monitorAnalyticsReader.running
    property bool analyticsLoading: analyticsReader.running
    property bool cacheLoading: reader.running
    property bool localDataLoading: analyticsLoading || cacheLoading || (root.opened && monitorAnalyticsLoading)
    property string loadingMessage: cacheLoading && !cacheReady ? "Reading cached limits…" : analyticsLoading ? "Reading local usage…" : root.opened && monitorAnalyticsLoading ? "Reading 24-hour usage…" : cacheLoading ? "Refreshing cached limits…" : analyticsError || (analyticsUpdatedAt ? "Local usage updated " + Qt.formatTime(new Date(analyticsUpdatedAt),"HH:mm") : "Waiting for local usage")
    property double analyticsUpdatedAt: 0
    function usageSum(rows) {
        let total={inputTokens:0,outputTokens:0,cachedInputTokens:0,cacheWriteInputTokens:0,totalTokens:0,steps:0,costUsd:null,costComplete:true,costEstimated:false,tokensComplete:true}
        for(let row of rows) {
            for(let key of ["inputTokens","outputTokens","cachedInputTokens","cacheWriteInputTokens","totalTokens","steps"]) total[key]+=Number(row[key] || 0)
            if(typeof row.costUsd === "number" && isFinite(row.costUsd) && row.costUsd >= 0) total.costUsd=Number(total.costUsd || 0)+row.costUsd
            else total.costComplete=false
            if(row.costComplete === false) total.costComplete=false
            if(row.costEstimated === true) total.costEstimated=true
            if(row.tokensComplete === false) total.tokensComplete=false
        }
        return total
    }
    function codexUsage(rows) {
        return usageSum(rows.map(r => ({inputTokens:r.inputTokens,outputTokens:r.outputTokens,cachedInputTokens:r.cachedInputTokens,cacheWriteInputTokens:r.cacheWriteInputTokens,totalTokens:r.totalTokens,steps:r.requestCount,costUsd:r.knownCostUsd === undefined ? r.estimatedCostUsd : r.knownCostUsd,costComplete:r.costComplete,costEstimated:r.costEstimated !== false})))
    }
    function accountUsage(account, usageSource) {
        let rows=usageSource ? usageSource.rows : root.analyticsRows
        let openCode=usageSource ? usageSource.openCode : root.openCodeAnalytics
        let clients=usageSource ? usageSource.clients : root.clientUsage
        let client=root.logo(account.provider)
        if(client === "codex") {
            let matching=rows.filter(r => r.id === account.id)
            return matching.length ? {available:true,totals:codexUsage(matching),scope:"This account",sourceKey:"codex:"+account.id,estimated:true} : {available:false}
        }
        if(client === "opencode") {
            if(openCode.status !== "ok") {
                if(usageSource) return {available:false}
                if(account.authKind === "free" && account.activity) return {available:true,totals:account.activity,scope:"Enabled free models · cached 7 days",sourceKey:"opencode:free",periodDays:7,partial:true}
                return {available:false}
            }
            let models=openCode.models || []
            let scope="All OpenCode usage on this device"
            let sourceProvider=account.usageProvider || "device"
            if(account.authKind === "free") {
                let ids=(account.freeModels || []).map(m => m.providerID+"/"+(m.modelID || m.id))
                models=models.filter(m => ids.includes(m.providerID+"/"+m.modelID));scope="Enabled free models"
            } else if(account.usageProvider) {
                models=models.filter(m => m.providerID === account.usageProvider);scope=account.usageProvider+" through OpenCode"
                if(!models.length) { models=openCode.models || [];scope="All OpenCode usage on this device";sourceProvider="device" }
            }
            if(!models.length) return {available:false}
            let totals=usageSum(models)
            return {available:true,totals:totals,scope:scope,sourceKey:account.authKind === "free" ? "opencode:free" : "opencode:"+sourceProvider,shared:sourceProvider === "device" && account.authKind !== "free",estimated:true}
        }
        let data=clients.find(c => c.provider === account.provider)
        if(!data || data.status !== "ok") return {available:false}
        let home=(data.accounts || []).find(p => p.id === account.id)
        if(home) return home.status === "empty" ? {available:false} : {available:true,totals:home.totals,scope:"This client profile",sourceKey:client+":"+account.id,estimated:data.estimated,partial:data.partial}
        let exact=(data.providers || []).find(p => p.providerID === account.usageProvider)
        return {available:true,totals:exact ? exact.totals : data.totals,scope:exact ? account.usageProvider+" through "+account.provider : "All "+account.provider+" usage on this device",sourceKey:client+":"+(exact ? account.usageProvider : "device"),shared:!exact,estimated:data.estimated,partial:data.partial}
    }
    property var overviewClients: analyticsUsageClients.filter(client => root.accounts.some(account => account.provider === client.provider))
    property int visibleClientCount: new Set(root.accounts.map(a => a.provider)).size
    property string overviewHeading: root.accounts.length+" account"+(root.accounts.length===1?"":"s")+". "+visibleClientCount+" client"+(visibleClientCount===1?"":"s")+"."
    property var overviewTotals: usageSum(overviewClients.map(c => c.totals))
    property int quotaAccountCount: accounts.filter(a => (a.windows || []).length > 0).length
    property int attentionAccountCount: accounts.filter(a => ["login_required","forbidden","rate_limited"].includes(a.status)).length
    property string usagePeriodText: analyticsPeriod === "1" ? "Last 24 hours" : "Last "+analyticsPeriod+" days"
    function usageCost(totals, showEstimate) {
        let value = root.analyticsCostText(totals.costUsd,typeof totals.costUsd === "number")
        if (value === "-") return value
        return (showEstimate !== false && totals.costEstimated ? "Est. " : "")+value+(totals.costComplete === false ? "+" : "")
    }
    function usageCostLabel(totals) {
        return totals.costEstimated ? totals.costComplete === false ? "Known estimated cost" : "Estimated cost" : totals.costComplete === false ? "Known cost" : "Usage cost"
    }
    function accountHasData(account) { return (account.windows || []).length>0 || (account.authKind === "free" && (account.freeModels || []).length>0) || root.hasUsageData(root.accountUsage(account)) }
    function hasUsageData(usage) { return !!usage.available }
    function authTier(account) {
        if(["oauth","chatgpt"].includes(account.authKind)) return 0
        if(account.authKind === "api_key") return 1
        return 2
    }
    function authLabel(account) {
        return root.authTier(account) === 0 ? "OAuth" : account.authKind === "api_key" ? "API key" : account.authKind === "free" ? "Free models" : account.authKind === "console" ? "Console" : ""
    }
    function accountRows(accounts) {
        let oauth=accounts.filter(r => root.authTier(r.account)===0)
        let api=accounts.filter(r => root.authTier(r.account)===1)
        let other=accounts.filter(r => root.authTier(r.account)===2)
        let rows=[]
        if(oauth.length===1 && api.length+other.length===1) return [[oauth[0],...api,...other]]
        for(let i=0;i<oauth.length;i+=2) rows.push(oauth.slice(i,i+2))
        // Keep a lone API account beside its free-model or unknown-account peer.
        if(api.length===1 && other.length===1) rows.push([api[0],other[0]])
        else for(let list of [api,other]) for(let i=0;i<list.length;i+=2) rows.push(list.slice(i,i+2))
        return rows
    }
    function overviewGroups(sourceAccounts, monitor) {
        let accounts = sourceAccounts || root.accounts
        let groups=[]
        for(let account of accounts) {
            let usage=monitor ? root.monitorAccountUsage(account) : root.accountUsage(account)
            let hasLimits=(account.windows || []).length>0
            let hasData=hasLimits || root.hasUsageData(usage)
            let group=groups.find(g => g.provider===account.provider)
            if(!group) { group={provider:account.provider,accounts:[],sharedUsage:[],sharedKeys:[],hasData:false};groups.push(group) }
            group.hasData=group.hasData || hasData
            group.accounts.push({account:account,usage:usage,hasLimits:hasLimits,hasData:hasData})
        }
        for(let group of groups) {
            let keys=[]
            for(let row of group.accounts) if(row.usage.available && !keys.includes(row.usage.sourceKey)) keys.push(row.usage.sourceKey)
            for(let key of keys) {
                let matches=group.accounts.filter(r => r.usage.sourceKey===key && root.hasUsageData(r.usage))
                if(matches.length>1) { group.sharedKeys.push(key);group.sharedUsage.push(matches[0].usage) }
            }
            group.accounts.sort((a,b) => root.authTier(a.account)-root.authTier(b.account) || Number(b.hasData)-Number(a.hasData) || String(a.account.name).localeCompare(String(b.account.name)))
            group.rows=root.accountRows(group.accounts)
        }
        let order=["Codex","OpenCode","Pi","Claude Code"]
        return groups.sort((a,b) => Number(b.hasData)-Number(a.hasData) || order.indexOf(a.provider)-order.indexOf(b.provider))
    }
    property var overviewAccountGroups: overviewGroups()
    function accountSummary(account) {
        if(account.authKind === "free") return root.compactValue(account)+" free models"
        if((account.windows || []).length) return account.status === "stale" ? "Last known limits" : "Limits available"
        if(account.status === "login_required") return "Sign-in needed for limits"
        return "Limits not reported"
    }

    property var displayAccounts: allAccounts.filter(a => !removedProvider(a.provider) && !hiddenProviders.includes(logo(a.provider)) && !hiddenAccounts.includes(String(a.id)))
    property var accounts: displayAccounts.filter(a => !prefs.hideUnavailableAccounts || !root.usageReady || root.accountHasData(a))
    function compactAccount(account) {
        return account.authKind === "free" || (!root.windowFor(account,300) && !root.windowFor(account,10080))
    }
    property var quotaAccounts: accounts.filter(a => !compactAccount(a))
    property var compactAccounts: accounts.filter(a => compactAccount(a))
    function extraWindows(account) { return (account.windows || []).filter(w => Number(w.minutes) !== 300 && Number(w.minutes) !== 10080) }
    function windowLabel(window) { return window.label || (window.minutes === 10080 ? "Weekly" : window.minutes === 300 ? "5-hour session" : window.minutes ? (window.minutes/60) + "h window" : "Quota") }
    function monitorWindows(account) {
        let windows = account && account.windows || []
        return prefs.hideApi ? windows.filter(w => [300,10080].includes(Number(w.minutes))) : windows
    }
    function monitorAccountUsage(account) {
        let data=root.monitorAnalyticsData || ({})
        let rows=(data.samples || []).filter(row => !hiddenProviders.includes(logo(row.provider)) && !hiddenAccounts.includes(String(row.id)))
        return root.accountUsage(account,{rows:rows,openCode:data.openCode || ({status:"not_detected",models:[]}),clients:data.clients || []})
    }
    function monitorAccountHasData(account) {
        return root.monitorWindows(account).length > 0 || (account.authKind === "free" && (account.freeModels || []).length > 0) || root.hasUsageData(root.monitorAccountUsage(account))
    }
    function monitorAccountVisible(account) {
        if (!root.monitorAnalyticsReady && !root.monitorWindows(account).length && !(account.authKind === "free" && (account.freeModels || []).length)) return false
        if (!root.monitorAccountHasData(account)) return false
        if (!prefs.hideApi) return true
        return root.authTier(account) === 0 && root.monitorWindows(account).length > 0
    }
    property var monitorAccounts: displayAccounts.filter(account => root.monitorAccountVisible(account))
    property var monitorQuotaAccounts: monitorAccounts.filter(a => !compactAccount(a))
    property var monitorAccountGroups: overviewGroups(monitorAccounts, true)
    property int monitorAccountCount: monitorAccounts.length
    onMonitorAnalyticsDataChanged: Qt.callLater(syncDrawerRows)
    onMonitorAnalyticsReadyChanged: Qt.callLater(syncDrawerRows)
    function windowHasValue(window) {
        if (!window) return false
        if (window.remainingUsd !== undefined && window.remainingUsd !== null) {
            let amount=Number(window.remainingUsd)
            return isFinite(amount) && amount >= 0
        }
        return root.remaining(window) >= 0
    }
    function windowAmount(window) {
        if (root.windowIsMoney(window)) return Number(window.remainingUsd)
        return Math.max(0,Math.round(root.remaining(window)))
    }
    function windowIsMoney(window) {
        if (!window || window.remainingUsd === undefined || window.remainingUsd === null) return false
        let amount=Number(window.remainingUsd)
        return isFinite(amount) && amount >= 0
    }
    function compactTitle(account) { return account.authKind === "free" ? "" : (account.windows || []).length ? "Budget" : root.authLabel(account) }
    function compactValue(account) {
        if (account.status === "stale") return "Last known data"
        if (account.authKind === "free") return (account.freeModels || []).length + " enabled"
        if ((account.windows || []).length) return account.windows.length + " limit" + (account.windows.length === 1 ? "" : "s")
        if (account.status === "no_allowance") return "No Go allowance"
        return !root.usageReady ? "Reading usage" : root.hasUsageData(root.accountUsage(account)) ? "Local usage" : "No local data"
    }
    function compactHint(account) {
        if (account.authKind === "free") return (account.freeModels || []).slice(0,12).map(m => m.name).join("\n") + ((account.freeModels || []).length > 12 ? "\nMore models in OpenCode" : "") + "\nRemaining free limits aren't reported."
        return root.accountStatus(account)
    }
    function freeLimitModels(account) {
        return (account.freeModels || []).filter(m => m.observation && m.observation.limitObservedAt && !(m.observation.lastSuccessAt > m.observation.limitObservedAt))
            .sort((a,b) => Number(b.observation.retryAt > root.now)-Number(a.observation.retryAt > root.now) || b.observation.limitObservedAt-a.observation.limitObservedAt)
    }
    function freeLimitText(model) {
        let o = model.observation || {}
        if (o.lastSuccessAt > o.limitObservedAt) return "Used after last limit"
        if (o.retryAt > root.now) return root.resetText(o.retryAt/1000).replace("Resets in", "Retry in")
        if (o.retryAt) return "Retry time passed"
        return "Limit observed; retry time unknown"
    }
    function freeActivityText(account) {
        let activity = account.activity
        if (!activity) return "Local usage unavailable"
        return activity.days + " days · " + root.countText(activity.steps) + " steps · " + root.countText(activity.totalTokens) + " tokens" + (account.activityStatus === "stale" ? " · cached" : account.activityStatus === "partial" ? " · partial" : "")
    }
    function openCodeModelName(model) {
        let free = allAccounts.find(a => a.authKind === "free")
        let entry = free && (free.freeModels || []).find(m => m.modelID === model.modelID && m.providerID === model.providerID)
        return entry ? entry.name : model.modelID
    }
    function openCodeObservation(model) {
        let free = allAccounts.find(a => a.authKind === "free")
        return free && (free.freeModels || []).find(m => m.modelID === model.modelID && m.providerID === model.providerID) || ({})
    }
    function removedProvider(provider) {
        let id = String(provider || "").toLowerCase().replace(/[^a-z0-9]/g, "")
        return id.startsWith("agentrouter") || id.startsWith("freegg")
    }
    // Rows are keyed by account IDs so cache refreshes keep gauges alive.
    property var drawerRows: []
    property var drawerAccountIds: {
        let ids=[]
        for(let row of drawerRows) ids=ids.concat(row)
        return ids
    }
    function syncDrawerRows() {
        let rows=[]
        for(let group of monitorAccountGroups) for(let row of group.rows) if(row.length) rows.push(row.map(item => String(item.account.id)))
        if(JSON.stringify(rows)!==JSON.stringify(drawerRows)) drawerRows=rows
    }
    onOverviewAccountGroupsChanged: Qt.callLater(syncDrawerRows)
    onMonitorAccountGroupsChanged: Qt.callLater(syncDrawerRows)
    Connections { target: prefs; function onHideApiChanged() { Qt.callLater(root.syncDrawerRows) } }
    property var hiddenProviders: parseList(prefs.hiddenProviders)
    property var hiddenAccounts: parseList(prefs.hiddenAccounts)
    function parseList(value) { try { let a = JSON.parse(value); return Array.isArray(a) ? a : [] } catch(e) { return [] } }
    function setHidden(key, value, hidden) {
        let list = parseList(prefs[key]).filter(x => x !== value)
        if (hidden) list.push(value)
        prefs[key] = JSON.stringify(list)
    }
    property var providerCatalog: {
        let result = [{id:"codex",name:"Codex"},{id:"claude",name:"Claude Code"},{id:"opencode",name:"OpenCode"},{id:"pi",name:"Pi"}]
        for (let a of allAccounts) {
            if (removedProvider(a.provider)) continue
            let id = logo(a.provider)
            if (id && !result.some(p => p.id === id)) result.push({id:id,name:a.provider})
        }
        return result
    }
    property var providerGroups: {
        let groups = [
            {name:"First-party agents",note:"Provider-operated coding agents",ids:["codex","claude"]},
            {name:"Coding clients",note:"Quotas belong to each connected provider account",ids:["opencode","pi"]},
            {name:"Other providers",note:"Additional model providers and integrations",ids:[]}
        ]
        let assigned = groups[0].ids.concat(groups[1].ids), rows = []
        for (let g of groups) {
            let items = providerCatalog.filter(p => g.ids.length ? g.ids.includes(p.id) : !assigned.includes(p.id))
            if (items.length) {
                rows.push({header:true,name:g.name,note:g.note,id:""})
                for (let p of items) rows.push(p)
            }
        }
        return rows
    }
    property string version: "0.2.0"
    property string settingsTab: "Overview"
    property string displayedSettingsTab: "Overview"
    property real pageSwapOpacity: 1
    property real pageSwapOffset: 0
    function commitSettingsPage() {
        displayedSettingsTab = settingsTab
        pageSpring.jump(0); pageDataClock.jump(0)
        pageScroll.cancelFlick(); pageScroll.contentY = pageScroll.originY
        Qt.callLater(function() { pageScroll.contentY = pageScroll.originY })
    }
    function settleSettingsPage() {
        pageChange.stop()
        if (displayedSettingsTab !== settingsTab) commitSettingsPage()
        pageSwapOpacity = 1; pageSwapOffset = 0
    }
    onSettingsTabChanged: {
        if (!settingsOpen || settingsContentReveal < 0.01 || prefs.motionStyle === "reduced") settleSettingsPage()
        else { pageChange.stop(); pageChange.start() }
    }
    SequentialAnimation {
        id: pageChange
        ParallelAnimation {
            NumberAnimation { target: root; property: "pageSwapOpacity"; to: 0; duration: root.motionDuration(0.4); easing.type: Easing.InCubic }
            NumberAnimation { target: root; property: "pageSwapOffset"; to: -6; duration: root.motionDuration(0.4); easing.type: Easing.InCubic }
        }
        ScriptAction { script: { root.commitSettingsPage(); root.pageSwapOffset = 6 } }
        ParallelAnimation {
            NumberAnimation { target: root; property: "pageSwapOpacity"; to: 1; duration: root.motionDuration(0.7); easing.type: Easing.OutCubic }
            NumberAnimation { target: root; property: "pageSwapOffset"; to: 0; duration: root.motionDuration(0.7); easing.type: Easing.OutCubic }
        }
    }
    Connections { target: prefs; function onMotionStyleChanged() { if (prefs.motionStyle === "reduced") root.settleSettingsPage() } }
    property var settingsPages: ["Overview","Appearance","Providers","Analytics","Behaviour","Shortcuts","Updates","About"]
    property var shortcutActions: [
        {id:"toggle",label:"Toggle dashboard",note:"Open or close the quota drawer",mods:"SUPER",key:"U"},
        {id:"settings",label:"Toggle control centre",note:"Open or close settings",mods:"SUPER SHIFT",key:"U"},
        {id:"analytics",label:"Open analytics",note:"Jump directly to token usage",mods:"SUPER ALT",key:"U"},
        {id:"refresh",label:"Refresh local view",note:"Read the existing cache, not the provider API",mods:"Disabled",key:"R"},
        {id:"dismiss",label:"Dismiss aether",note:"Close both surfaces",mods:"Disabled",key:"Escape"}
    ]
    property var shortcutModifiers: ["Disabled","SUPER","SUPER SHIFT","SUPER CTRL","SUPER ALT","SUPER CTRL SHIFT","SUPER CTRL ALT","SUPER SHIFT ALT","CTRL ALT","CTRL SHIFT","ALT SHIFT"]
    property var shortcutKeys: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".split("").concat(["F1","F2","F3","F4","F5","F6","F7","F8","F9","F10","F11","F12","Escape","space"])
    property var savedBindings: {
        try {
            let v = JSON.parse(prefs.shortcutBindings)
            return v && typeof v === "object" && !Array.isArray(v) ? v : ({})
        } catch(e) { return ({}) }
    }
    function bindingFor(action) {
        let saved = savedBindings[action.id] || {}
        return {mods: shortcutModifiers.includes(saved.mods) ? saved.mods : action.mods, key: shortcutKeys.includes(saved.key) ? saved.key : action.key}
    }
    function setBinding(action, field, value) {
        let next = Object.assign({}, savedBindings)
        let binding = bindingFor(action)
        binding[field] = value
        next[action.id] = binding
        prefs.shortcutBindings = JSON.stringify(next)
    }
    property bool duplicateBindings: {
        let seen = new Set()
        for (let action of shortcutActions) {
            let b = bindingFor(action)
            if (b.mods === "Disabled") continue
            let name = b.mods + "+" + b.key
            if (seen.has(name)) return true
            seen.add(name)
        }
        return false
    }
    property string hyprlandBindings: {
        let lines = []
        if (prefs.globalShortcutsEnabled) {
            for (let action of shortcutActions) {
                let b = bindingFor(action)
                if (b.mods === "Disabled") continue
                let command = "qs -c aether ipc call dashboard " + action.id
                if (prefs.bindSyntax === "lua") lines.push('hl.bind("' + b.mods.split(" ").join(" + ") + ' + ' + b.key + '", hl.dsp.exec_cmd("' + command + '"))')
                else lines.push("bind = " + b.mods + ", " + b.key + ", exec, " + command)
            }
        }
        return lines.join("\n")
    }
    property var activeDropdown: null
    function selectPage(name) {
        if (!settingsPages.includes(name)) return
        if (activeDropdown) activeDropdown.close()
        if (settingsTab === name) { pageScroll.cancelFlick(); pageScroll.contentY = pageScroll.originY }
        settingsTab = name
        if (name === "Updates") runUpdater("status")
        if (name === "Analytics") refreshAnalytics()
    }
    function openSettings(name) {
        hide()
        settingsOpen = true
        if (name) selectPage(name)
    }
    function refreshView() {
        if (!reader.running) reader.running = true
        refreshAnalytics(true)
        refreshMonitorAnalytics(true)
    }
    function dismissAll() { if (activeDropdown) activeDropdown.close(); settingsOpen = false; hide() }
    property var updateInfo: ({message:"No update check yet", installed:"", candidate:""})
    property string updateAction: "status"
    function runUpdater(action) {
        if (updateReader.running) return
        prefs.sync()
        // Installation must survive a live QML reload or closing aether.
        if (action === "apply" || action === "rollback") {
            root.updateInfo = Object.assign({}, root.updateInfo, {message:"Starting " + action + "…", busy:true})
            Quickshell.execDetached([Quickshell.env("HOME") + "/.local/bin/aether-update", action, prefs.updateChannel])
            return
        }
        updateAction = action
        updateReader.running = true
    }
    Timer {
        interval: 4000; repeat: true
        running: root.settingsOpen && root.settingsTab === "Updates"
        onTriggered: if (!updateReader.running) root.runUpdater("status")
    }
    Process {
        id: updateReader
        command: [Quickshell.env("HOME") + "/.local/bin/aether-update", root.updateAction, prefs.updateChannel]
        stdout: StdioCollector { onStreamFinished: {
            try { root.updateInfo = JSON.parse(text) }
            catch(e) { root.updateInfo = {message:"Updater unavailable. Run the full installer.", installed:"", candidate:""} }
        } }
    }
    property string analyticsPeriod: "7"
    property string analyticsMetric: "tokens"
    property real analyticsMetricSwap: 1
    onAnalyticsMetricChanged: {
        if (prefs.motionStyle === "reduced") analyticsMetricSwap = 1
        else { analyticsMetricSwap = 0; analyticsMetricSwapTimer.restart() }
    }
    Timer { id: analyticsMetricSwapTimer; interval: 70; onTriggered: root.analyticsMetricSwap = 1 }
    Behavior on analyticsMetricSwap { enabled: prefs.motionStyle !== "reduced"; NumberAnimation { duration: root.dataDuration(0.42); easing.type: Easing.OutCubic } }
    property string analyticsClient: "all"
    property string analyticsVendor: "all"
    property var analyticsCache: ({})
    function applyAnalytics(data, updated) {
        analyticsSamples = data.samples || []
        openCodeAnalytics = data.openCode || ({status:"not_detected"})
        clientUsage = data.clients || []
        usageReady = true; analyticsError = ""; analyticsUpdatedAt = updated
    }
    property var analyticsSamples: []
    property var openCodeAnalytics: ({status:"not_detected"})
    property var openCodeModels: (openCodeAnalytics.models || []).slice().sort((a,b) => b.totalTokens-a.totalTokens)
    Process {
        id: analyticsReader
        property string requestedPeriod: "7"
        command: [Quickshell.env("HOME") + "/.local/bin/aether", "analytics", requestedPeriod]
        onExited: (code, status) => {
            if (requestedPeriod !== root.analyticsPeriod) Qt.callLater(root.refreshAnalytics)
            else if (code !== 0) { root.usageReady = true; root.analyticsError = "Could not update local usage. Refresh to retry." }
        }
        stdout: StdioCollector { onStreamFinished: {
            try {
                let data = JSON.parse(text), updated = Date.now()
                let cache = Object.assign({},root.analyticsCache)
                cache[analyticsReader.requestedPeriod] = {data:data,updated:updated}
                root.analyticsCache = cache
                if (analyticsReader.requestedPeriod === root.analyticsPeriod) root.applyAnalytics(data,updated)
            } catch(e) {
                if (analyticsReader.requestedPeriod === root.analyticsPeriod) { root.usageReady = true; root.analyticsError = "Could not read local usage. Refresh to retry." }
            }
        } }
    }
    function refreshAnalytics(force) {
        if (analyticsReader.running) return
        let cached = analyticsCache[analyticsPeriod]
        if (!force && cached && Date.now()-cached.updated < 30000) return
        analyticsError = ""; analyticsReader.requestedPeriod = analyticsPeriod; analyticsReader.running = true
    }
    property double monitorAnalyticsUpdatedAt: 0
    function refreshMonitorAnalytics(force) {
        if (monitorAnalyticsReader.running) return
        if (!force && monitorAnalyticsReady && Date.now()-monitorAnalyticsUpdatedAt < 30000) return
        monitorAnalyticsError = ""
        monitorAnalyticsReader.running = true
    }
    Process {
        id: monitorAnalyticsReader
        command: [Quickshell.env("HOME") + "/.local/bin/aether", "analytics", "1"]
        onExited: (code, status) => {
            if (code !== 0) {
                root.monitorAnalyticsReady = true
                root.monitorAnalyticsError = "Could not refresh 24-hour local usage."
            }
        }
        stdout: StdioCollector { onStreamFinished: {
            try {
                root.monitorAnalyticsData = JSON.parse(text)
                root.monitorAnalyticsUpdatedAt = Date.now()
                root.monitorAnalyticsReady = true
                root.monitorAnalyticsError = ""
            } catch(e) {
                root.monitorAnalyticsReady = true
                root.monitorAnalyticsError = "Could not read 24-hour local usage."
            }
        } }
    }
    property var analyticsRows: {
        return analyticsSamples.filter(a => !hiddenProviders.includes(logo(a.provider)) && !hiddenAccounts.includes(String(a.id)))
    }
    property var analyticsAccounts: {
        let grouped = {}
        for (let sample of analyticsRows) {
            let id = String(sample.id)
            if (!grouped[id]) grouped[id] = {id:id,name:sample.name,authKind:sample.authKind,input:0,output:0,requests:0}
            grouped[id].input += Number(sample.inputTokens || 0)
            grouped[id].output += Number(sample.outputTokens || 0)
            grouped[id].requests += Number(sample.requestCount || 0)
        }
        return Object.values(grouped).sort((a,b) => b.input + b.output - a.input - a.output)
    }
    function providerColor(provider) {
        switch (logo(provider)) {
        case "codex": return lightTheme ? "#111111" : "#ffffff"
        case "claude": return lightTheme ? "#ba633e" : "#ef9664"
        case "opencode": return "#70b4d8"
        case "grok": return "#9b91e5"
        case "pi": return "#57b896"
        case "openrouter": return "#b68bdd"
        case "deepseek": return "#4c9bd1"
        default: return weeklyColor
        }
    }
    // Normalize timelines once so the chart and model table share the same scope.
    property var analyticsAllSamples: {
        let samples = analyticsRows.map(row => Object.assign({},row,{client:"Codex",steps:row.requestCount,costUsd:row.knownCostUsd === undefined ? row.estimatedCostUsd : row.knownCostUsd,costEstimated:row.costEstimated !== false}))
        if (!hiddenProviders.includes("opencode") && (openCodeAnalytics.timeline || {}).status === "ok")
            samples = samples.concat((openCodeAnalytics.timeline.samples || []).map(row => Object.assign({},row,{client:"OpenCode"})))
        for (let client of clientUsage) {
            if (client.status !== "ok" || hiddenProviders.includes(logo(client.provider))) continue
            samples = samples.concat((client.samples || []).filter(row => !hiddenAccounts.includes(String(row.id))).map(row => Object.assign({},row,{client:client.provider})))
        }
        return samples
    }
    property var analyticsVendors: Array.from(new Set(analyticsAllSamples.filter(row => analyticsClient !== "all" && row.client === analyticsClient).map(row => row.providerID))).sort()
    property var analyticsScopedSamples: analyticsAllSamples.filter(row => (analyticsClient === "all" || row.client === analyticsClient) && (analyticsVendor === "all" || row.providerID === analyticsVendor))
    function analyticsSeries(byModel) {
        let interval = analyticsPeriod === "1" ? 3600 : 86400
        let now = Math.floor((analyticsUpdatedAt || Date.now())/1000)
        let start = Math.floor((now-Number(analyticsPeriod)*86400)/interval)*interval
        let end = Math.floor(now/interval)*interval
        let groups = ({})
        for (let sample of analyticsScopedSamples) {
            let modelName = sample.modelID || "Unknown model"
            let key = byModel ? JSON.stringify([sample.client,sample.providerID,modelName]) : analyticsClient === "all" ? sample.client : sample.providerID
            if (!groups[key]) groups[key] = {id:key,name:byModel ? (analyticsClient === "all" ? sample.client+" · " : "")+sample.providerID+"/"+modelName : key,provider:sample.client,total:0,values:({}),estimated:({}),color:byModel ? analyticsModelColor(key,sample.client) : analyticsClient === "all" || analyticsVendors.length <= 1 ? providerColor(sample.client) : analyticsModelColor(key,sample.client)}
            let value = analyticsMetric === "cost" ? sample.costUsd : sample.totalTokens
            if (typeof value !== "number" || !isFinite(value)) continue
            let time = Math.floor(Number(sample.time)/interval)*interval
            groups[key].values[time] = (groups[key].values[time] || 0)+value
            groups[key].total += value
            if (sample.costEstimated) groups[key].estimated[time] = true
        }
        let ranked = Object.values(groups).filter(group => Object.keys(group.values).length).sort((a,b) => b.total-a.total || a.name.localeCompare(b.name))
        if (byModel && ranked.length > 6) {
            let other = {id:"other",name:"Other",color:muted,total:0,values:({}),estimated:({})}
            for (let group of ranked.slice(5)) for (let [time,value] of Object.entries(group.values)) {
                other.values[time] = (other.values[time] || 0)+value; other.total += value
                if (group.estimated[time]) other.estimated[time] = true
            }
            ranked = ranked.slice(0,5).concat([other])
        }
        return ranked.map(group => {
            let points = []
            for (let time=start;time<=end;time+=interval) points.push({time:time,value:group.values[time] || 0,estimated:!!group.estimated[time]})
            return {id:group.id,name:group.name,provider:group.provider,color:group.color,points:points}
        })
    }
    property var analyticsPlot: analyticsSeries(false)
    property var analyticsUsageClients: {
        let clients=[]
        if (analyticsRows.length) clients.push({provider:"Codex",totals:codexUsage(analyticsRows)})
        if (openCodeAnalytics.status === "ok" && !hiddenProviders.includes("opencode")) clients.push({provider:"OpenCode",totals:openCodeAnalytics.totals})
        for (let client of clientUsage) {
            if (client.status !== "ok" || client.provider === "OpenCode" || hiddenProviders.includes(logo(client.provider))) continue
            let profiles=(client.accounts || []).filter(account => !hiddenAccounts.includes(String(account.id)))
            if ((client.accounts || []).length && !profiles.length) continue
            clients.push(Object.assign({},client,{totals:profiles.length ? usageSum(profiles.map(profile => profile.totals)) : client.totals}))
        }
        return clients.sort((a,b) => Number(b.totals.totalTokens || 0)-Number(a.totals.totalTokens || 0))
    }
    property var analyticsAllModels: {
        let grouped = ({})
        for (let sample of analyticsAllSamples) {
            if (sample.client === "OpenCode") continue
            let key = JSON.stringify([sample.client,sample.providerID,sample.modelID])
            if (!grouped[key]) grouped[key] = {client:sample.client,providerID:sample.providerID,modelID:sample.modelID || "Unknown model",rows:[]}
            grouped[key].rows.push(sample)
        }
        let models = Object.values(grouped).map(group => Object.assign({client:group.client,providerID:group.providerID,modelID:group.modelID},usageSum(group.rows)))
        if (!hiddenProviders.includes("opencode") && openCodeAnalytics.status === "ok")
            models = models.concat(openCodeModels.map(model => Object.assign({client:"OpenCode"},model)))
        return models.sort((a,b) => b.totalTokens-a.totalTokens)
    }
    property var analyticsModels: analyticsAllModels.filter(model => (analyticsClient === "all" || model.client === analyticsClient) && (analyticsVendor === "all" || model.providerID === analyticsVendor))
    property var analyticsUsageTotals: analyticsVendor !== "all" ? usageSum(analyticsModels) : usageSum(analyticsUsageClients.filter(client => analyticsClient === "all" || client.provider === analyticsClient).map(client => client.totals))
    property var analyticsComposition: {
        let totals=analyticsUsageTotals
        return [
            {name:"Input",value:Math.max(0,totals.inputTokens-totals.cachedInputTokens-totals.cacheWriteInputTokens),color:providerColor("Codex")},
            {name:"Cache read",value:totals.cachedInputTokens,color:providerColor("OpenCode")},
            {name:"Cache write",value:totals.cacheWriteInputTokens,color:providerColor("Claude Code")},
            {name:"Output",value:totals.outputTokens,color:providerColor("Pi")},
            {name:"Unclassified",value:Math.max(0,totals.totalTokens-totals.inputTokens-totals.outputTokens),color:muted}
        ].filter(part => part.value > 0)
    }
    property var analyticsModelPlot: analyticsSeries(true)
    property var analyticsChartSeries: prefs.chartMode === "bars" && prefs.analyticsBarsView === "model" ? analyticsModelPlot : analyticsPlot
    property int analyticsHoverIndex: -1
    function analyticsModelColor(id, parent) {
        if (id === "other") return muted
        let siblings = analyticsAllModels.filter(model => model.client === parent).map(model => JSON.stringify([model.client,model.providerID,model.modelID])).sort()
        let index = siblings.indexOf(id)
        if (index < 0) {
            index = 0
            for (let i=0;i<id.length;i++) index = (index*31+id.charCodeAt(i))>>>0
        }
        let base = Qt.darker(providerColor(parent),1)
        let shade = index%6
        if (logo(parent) === "codex") {
            let gray = (lightTheme ? [0.08,0.22,0.34,0.43,0.51,0.16] : [1,0.84,0.70,0.60,0.52,0.92])[shade]
            return Qt.rgba(gray,gray,gray,1)
        }
        let lightness = (lightTheme ? [0.35,0.43,0.51,0.58,0.31,0.47] : [0.66,0.55,0.76,0.47,0.84,0.61])[shade]
        return Qt.hsla(base.hslHue,base.hslSaturation,lightness,1)
    }
    function analyticsCostText(value, complete) {
        if (!complete || typeof value !== "number" || !isFinite(value)) return "-"
        return value === 0 ? "$0.00" : costText(value)
    }
    function analyticsTooltipText(index) {
        let series=analyticsChartSeries
        if (index < 0 || !series.length || !series[0].points[index]) return ""
        let point=series[0].points[index]
        let date=analyticsPeriod === "1" ? Qt.formatDateTime(new Date(point.time*1000),"ddd HH:mm") : Qt.formatDate(new Date(point.time*1000),"ddd, MMM d")
        let rows=series.map(item => {
            let value=item.points[index] ? Number(item.points[index].value || 0) : 0
            let label=item.name || item.provider
            return value > 0 ? label+"  "+(analyticsMetric === "cost" ? (item.points[index].estimated ? "Est. " : "")+analyticsCostText(value,true) : countText(value)) : ""
        }).filter(value => value.length)
        return [date,...rows].join("\n")
    }
    function countText(value) {
        value = Number(value || 0)
        if (value >= 1000000000) return (value/1000000000).toFixed(1) + "B"
        if (value >= 1000000) return (value/1000000).toFixed(1) + "M"
        if (value >= 10000) return (value/1000).toFixed(1) + "K"
        return value.toLocaleString()
    }
    function costText(value) {
        if (typeof value !== "number" || !isFinite(value) || value < 0) return "-"
        if (value === 0) return "$0.00"
        if (Number(value) < 0.01) return "<$0.01"
        return "$" + Number(value).toFixed(2)
    }
    onAnalyticsPeriodChanged: {
        let cached = analyticsCache[analyticsPeriod]
        if (cached) applyAnalytics(cached.data,cached.updated)
        else { analyticsSamples = []; clientUsage = []; usageReady = false; openCodeAnalytics = ({status:"loading"}); analyticsUpdatedAt = 0 }
        refreshAnalytics()
    }
    onAnalyticsClientChanged: analyticsVendor = "all"
    onSettingsOpenChanged: if (settingsOpen) { pageSpring.jump(0); pageDataClock.jump(0); if (!reader.running) reader.running = true; refreshAnalytics(); if (settingsTab === "Updates") runUpdater("status") } else { settleSettingsPage(); if (activeDropdown) activeDropdown.close() }
    Timer { interval: 30000; repeat: true; running: root.settingsOpen || root.opened; onTriggered: { root.now = Date.now(); root.refreshAnalytics(true); root.refreshMonitorAnalytics(true) } }
    HyprlandFocusGrab {
        id: menuGrab
        windows: [settingsPanel,drawer]
        active: root.hyprlandAvailable && (root.settingsOpen || root.opened)
        onCleared: if (root.settingsOpen || root.opened) root.dismissAll()
    }
    property string accountSnapshot: ""
    property var brandIndex: ({})
    property string brandDirectory: (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/quickshell/aether/brand-icons"
    Component.onCompleted: {
        if (prefs.motionRevision < 5) {
            // Revision 3 stored data timing in the interface preference.
            if (prefs.motionRevision === 3) {
                prefs.dataMotionMs = Math.max(1200,Math.min(2800,prefs.motionMs))
                prefs.motionMs = 240
            }
            if (prefs.motionMs === 820) prefs.motionMs = 240
            if (prefs.dataMotionMs === 1800) prefs.dataMotionMs = 450
            prefs.motionRevision = 5
        }
        if (prefs.motionStyle === "liquid") prefs.motionStyle = "smooth"
        if (prefs.hotspotRevision < 1) {
            if (prefs.hotspotSize < 32) prefs.hotspotSize = 40
            prefs.hotspotRevision = 1
        }
        syncDrawerRows()
        Qt.callLater(root.refreshAnalytics)
        Qt.callLater(root.refreshMonitorAnalytics)
        scheduleFullscreenRefresh()
        if (!reader.running) reader.running = true
        if (!brandReader.running) brandReader.running = true
    }
    Process {
        id: brandReader
        command: ["cat", root.brandDirectory + "/index.json"]
        stdout: StdioCollector { onStreamFinished: {
            try { root.brandIndex = JSON.parse(text) } catch(e) { root.brandIndex = {} }
        } }
    }
    function brandSource(name) {
        let variant = root.lightTheme ? "light" : "dark"
        if (name === "openai") name = "codex"
        if (["codex","claude","opencode","pi"].includes(name)) return Qt.resolvedUrl("provider-logos/" + name + "-" + variant + ".png")
        let entry = root.brandIndex[name]
        let filename = entry && entry[variant]
        if (filename !== name + "-" + variant + ".png" || !/^[a-z0-9]{1,64}-(dark|light)\.png$/.test(filename)) return ""
        return Qt.resolvedUrl("brand-icons/" + filename)
    }
    onOpenedChanged: if (opened) { if (Date.now()-analyticsUpdatedAt > 30000) root.refreshAnalytics(); root.refreshMonitorAnalytics() }
    property bool opened: false
    property bool pinned: false
    property double now: Date.now()
    property string status: "Waiting for cache"
    property var palette: ({})
    property string schemeMode: "dark"
    // Mono is the new default. Caelestia is opt-in, as are built-in schemes.
    property var schemeChoices: [
        {id:"mono",name:"Mono",note:"Pure black · white",swatch:["#000000","#ffffff","#9b9b9b"],light:false},
        {id:"mono-light",name:"Mono Light",note:"White · ink",swatch:["#ffffff","#171717","#606060"],light:true},
        {id:"caelestia",name:"Caelestia",note:"Follow the system palette",swatch:[palette.surface || "#202020",palette.primary || "#bcbcbc",palette.tertiary || "#929292"]},
        {id:"midnight",name:"Midnight",note:"Deep navy · ice",swatch:["#0b1220","#9bcaff","#a8b9ff"],light:false,p:{surface:"#0b1220",onSurface:"#edf3ff",surfaceContainer:"#162033",primaryContainer:"#24374f",outlineVariant:"#34455f",surfaceContainerHighest:"#2a3951",primary:"#9bcaff",tertiary:"#a8b9ff",onSurfaceVariant:"#b1c3da",error:"#ffb4ab",onPrimaryContainer:"#e0edff"}},
        {id:"lavender",name:"Lavender",note:"Soft violet · rose",swatch:["#181725","#cbbaff","#f2b7db"],light:false,p:{surface:"#181725",onSurface:"#f3eeff",surfaceContainer:"#25243a",primaryContainer:"#393052",outlineVariant:"#494361",surfaceContainerHighest:"#37344e",primary:"#cbbaff",tertiary:"#f2b7db",onSurfaceVariant:"#c6bddb",error:"#ffb4ab",onPrimaryContainer:"#f1e8ff"}},
        {id:"forest",name:"Forest",note:"Evergreen · sage",swatch:["#0e1b17","#a5d7b7","#d2cb99"],light:false,p:{surface:"#0e1b17",onSurface:"#e4f3e9",surfaceContainer:"#1b2c24",primaryContainer:"#2c4537",outlineVariant:"#3c5445",surfaceContainerHighest:"#304638",primary:"#a5d7b7",tertiary:"#d2cb99",onSurfaceVariant:"#b8cdbf",error:"#ffb4ab",onPrimaryContainer:"#e2f6e8"}},
        {id:"ember",name:"Ember",note:"Charcoal · warm amber",swatch:["#1b1512","#ffc28b","#e8b4a1"],light:false,p:{surface:"#1b1512",onSurface:"#fff0e6",surfaceContainer:"#2b201b",primaryContainer:"#4b3224",outlineVariant:"#614638",surfaceContainerHighest:"#48352b",primary:"#ffc28b",tertiary:"#e8b4a1",onSurfaceVariant:"#d6bfb2",error:"#ffb4ab",onPrimaryContainer:"#ffe6ce"}},
        {id:"paper",name:"Paper",note:"Warm ivory · graphite",swatch:["#f8f5ef","#72523b","#70634c"],light:true,p:{surface:"#f8f5ef",onSurface:"#262019",surfaceContainer:"#eee9df",primaryContainer:"#e7d8c6",outlineVariant:"#cfc4b6",surfaceContainerHighest:"#e1d8cb",primary:"#72523b",tertiary:"#70634c",onSurfaceVariant:"#645b51",error:"#a52d2d",onPrimaryContainer:"#352419"}}
    ]
    property var selectedScheme: schemeChoices.find(x => x.id === prefs.colorScheme) || schemeChoices[0]
    property bool caelestiaRunning: false
    property bool caelestiaAvailable: caelestiaRunning && !!palette.surface && !!palette.onSurface
    property bool themeActive: prefs.colorScheme === "caelestia" && caelestiaAvailable
    property string caelestiaReason: "Install and start Caelestia Shell and generate its colour scheme. Aether requires a running standard caelestia Quickshell instance and a readable palette."
    Process {
        id: caelestiaProbe
        command: ["qs", "-c", "caelestia", "list", "-j"]
        stdout: StdioCollector { onStreamFinished: {
            try { let instances = JSON.parse(text); root.caelestiaRunning = Array.isArray(instances) && instances.some(i => Number(i.pid) > 0) }
            catch(e) { root.caelestiaRunning = false }
        } }
        onExited: (code, status) => { if (code !== 0) root.caelestiaRunning = false }
    }
    Timer {
        interval: 12000; repeat: true; triggeredOnStart: true
        running: root.settingsOpen || prefs.colorScheme === "caelestia"
        onTriggered: if (!caelestiaProbe.running) caelestiaProbe.running = true
    }
    property bool lightTheme: themeActive ? schemeMode === "light" : !!selectedScheme.light
    property var activePalette: themeActive ? palette : selectedScheme.p || ({})
    property color onAccent: tone("onPrimary", lightTheme ? "#ffffff" : "#101010")
    property var installedFonts: Qt.fontFamilies()
    property string sans: prefs.fontChoice !== "auto" && installedFonts.includes(prefs.fontChoice) ? prefs.fontChoice : installedFonts.indexOf("Inter") >= 0 ? "Inter" : installedFonts.indexOf("Manrope") >= 0 ? "Manrope" : installedFonts.indexOf("Rubik") >= 0 ? "Rubik" : "Noto Sans"
    property string monoFont: installedFonts.indexOf("JetBrains Mono") >= 0 ? "JetBrains Mono" : sans
    property real animatedHeight: naturalHeight
    property real naturalHeight: Math.max(148, Math.min(drawer.height - 12, content.implicitHeight + 32))
    Behavior on animatedHeight { NumberAnimation { duration: root.motionDuration(0.55); easing.type: Easing.InOutSine } }
    // Independent interface and data clocks, advanced by Qt's animation driver.
    function motionDuration(factor) {
        if (prefs.motionStyle === "reduced") return 0
        return Math.round(Math.max(120, prefs.motionMs) * factor * (prefs.motionStyle === "smooth" ? 1.12 : 1))
    }
    function controlDuration() { return prefs.motionStyle === "reduced" ? 0 : Math.max(80,Math.min(140,root.motionDuration(0.4))) }
    function dataDuration(factor) {
        return prefs.motionStyle === "reduced" ? 0 : Math.round(Math.max(200,prefs.dataMotionMs)*factor)
    }
    component MotionValue: Item {
        id: motion
        visible: false; width: 0; height: 0
        property real targetValue: 0
        property real value: 0
        property real factor: 1
        property bool dataMotion: false
        property bool proportional: false
        property bool animateInitial: false
        property int curve: Easing.OutCubic
        property bool instant: prefs.motionStyle === "reduced"
        property bool ready: false
        function retarget() {
            if (!ready) return
            tween.stop()
            if (instant || Math.abs(targetValue-value) < 0.00001) {
                value = targetValue
                return
            }
            // Reverse from the current position, rather than resetting it.
            tween.from = value
            tween.to = targetValue
            tween.duration = Math.max(1, Math.round((dataMotion ? root.dataDuration(factor) : root.motionDuration(factor)) * (proportional ? Math.min(1, Math.abs(targetValue-value)) : 1)))
            tween.start()
        }
        function jump(next) {
            tween.stop()
            value = instant ? targetValue : next
            retarget()
        }
        // A child-owned timer coalesces binding changes and is cancelled if a
        // transient delegate is destroyed before its retarget is evaluated.
        onTargetValueChanged: retargetTimer.restart()
        onInstantChanged: retarget()
        Component.onCompleted: {
            value = animateInitial && !instant ? 0 : targetValue
            ready = true
            if (animateInitial) retarget()
        }
        NumberAnimation {
            id: tween
            target: motion; property: "value"
            easing.type: motion.curve
        }
        Timer { id: retargetTimer; interval: 1; onTriggered: motion.retarget() }
    }
    function unit(v) { return Math.max(0, Math.min(1, v)) }
    function smooth(t) { t = unit(t); return t*t*(3-2*t) }
    function quintic(t) { t = unit(t); return t*t*t*(t*(t*6-15)+10) }
    // One reversible timeline keeps the panel, cards and their details in order.
    // Geometry settles first; each content stage gets the same easing window.
    MotionValue { id: drawerSpring; targetValue: root.opened ? 1 : 0; proportional: true; factor: 2.2; curve: Easing.Linear }
    property real reveal: quintic(drawerSpring.value / 0.62)
    function surfaceBounce(progress, width, height) {
        if (prefs.motionStyle === "reduced") return 0
        let phase = unit((progress - 0.35) / 0.65)
        let amplitude = Math.min(0.012, 4 / Math.max(1, width, height))
        return amplitude * Math.sin(2 * Math.PI * phase) * Math.pow(Math.sin(Math.PI * phase), 2)
    }
    function drawerBounce(progress) { return surfaceBounce(progress,panelWidth,panelHeight) }
    MotionValue { id: settingsSpring; targetValue: root.settingsOpen ? 1 : 0; proportional: true; factor: 2.2; curve: Easing.Linear }
    property real settingsReveal: quintic(settingsSpring.value / 0.62)
    property real settingsContentReveal: quintic((settingsSpring.value - 0.44) / 0.30)
    MotionValue { id: pageSpring; targetValue: root.settingsOpen && root.settingsContentReveal > 0.01 ? 1 : 0; factor: 1.05; proportional: true; curve: Easing.Linear }
    MotionValue { id: pageDataClock; targetValue: root.settingsOpen ? 1 : 0; factor: 1.40; dataMotion: true; proportional: true; curve: Easing.Linear }
    function heightProgress(p) { return p }
    function pageStage(i) {
        if (prefs.motionStyle === "reduced") return 1
        let delay = prefs.staggerEnabled ? Math.min(0.5,Math.min(120,Math.max(0,i)*12)/Math.max(1,root.motionDuration(1.05))) : 0
        return smooth((unit(pageSpring.value)-delay)/(1-delay))
    }
    function pageDataProgress(i) {
        if (prefs.motionStyle === "reduced") return 1
        let delay = 0.20 + (prefs.staggerEnabled ? Math.min(i,8)*0.015 : 0)
        return unit((pageDataClock.value-delay)/0.68)
    }
    component ItemGrowth: Scale {
        property real stage: 1
        origin.x: 0; origin.y: 0
        xScale: 0.985 + 0.015*stage
        yScale: 0.985 + 0.015*stage
    }
    property real finalPanelX: 6 + (drawer.width-12-panelWidth)*ax
    property real finalPanelY: 6 + (drawer.height-12-panelHeight)*ay
    // Anchor coordinates in the stable overlay: 0 = near edge, 0.5 = centre, 1 = far edge.
    property real ax: prefs.hotspot.indexOf("left") >= 0 ? 0 : prefs.hotspot.indexOf("right") >= 0 ? 1 : 0.5
    property real ay: prefs.hotspot.indexOf("top") >= 0 ? 0 : prefs.hotspot.indexOf("bottom") >= 0 ? 1 : 0.5
    property real panelWidth: Math.max(1, drawer.width - 12)
    property real panelHeight: Math.min(drawer.height - 12, animatedHeight)
    property bool rings: prefs.viewMode === "rings"
    property color sessionColor: tone("primary", lightTheme ? "#222222" : "#e8e8e8")
    property color weeklyColor: tone("tertiary", lightTheme ? "#606060" : "#9b9b9b")
    property var drawerStages: {
        let next = 2
        let ordered = drawerAccountIds.map(id => monitorAccounts.find(a => String(a.id)===id)).filter(Boolean)
        let starts = ordered.map(account => {
            let start = next
            let compact = compactAccount(account)
            let status = account.status !== "ok" ? 1 : 0
            next += compact ? 3 + root.monitorWindows(account).length : 2 + status + (rings ? 2 + root.monitorWindows(account).filter(w => Number(w.minutes) !== 300 && Number(w.minutes) !== 10080).length : root.monitorWindows(account).length)
            return start
        })
        let footer = Math.max(3,next)
        return {accounts:starts,footer:footer,count:footer+1}
    }
    function stagger(i) {
        if (prefs.motionStyle === "reduced") return root.opened ? 1 : 0
        let spacing = prefs.staggerEnabled ? Math.min(0.055,0.26/Math.max(1,drawerStages.count-1)) : 0
        let start = 0.44 + Math.max(0,i)*spacing
        return quintic((drawerSpring.value-start)/0.30)
    }
    function windowFor(account, minutes) {
        let windows = account.windows || []
        return windows.find(w => Number(w.minutes) === minutes) || null
    }
    function remaining(w) {
        return w && w.remaining !== null && w.remaining !== undefined && isFinite(Number(w.remaining)) ? Math.max(0, Math.min(100, Number(w.remaining))) : -1
    }
    property bool settingsOpen: false
    Settings { id: prefs; location: "file:" + (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/quickshell/aether/preferences.ini"; category: "AetherUI"; property bool followTheme: true; property bool hoverEnabled: true; property bool fullscreenOverride: false; property int motionMs: 240; property int dataMotionMs: 450; property int dismissDelay: 350; property int drawerWidth: 390; property int layoutWidth: 360; property int cacheSeconds: 5; property string viewMode: "grid"; property string hotspot: "top-right"; property bool staggerEnabled: true; property string hiddenProviders: "[]"; property string hiddenAccounts: "[]"; property string chartMode: "line"; property string analyticsBarsView: "daily"; property int hotspotSize: 40; property int hotspotRevision: 0; property string fontChoice: "auto"; property int cardRadius: 24; property string colorScheme: "mono"; property bool edgeFades: true; property int fadeDepth: 28; property bool localShortcutsEnabled: true; property bool globalShortcutsEnabled: true; property string shortcutBindings: "{}"; property string bindSyntax: "conf"; property string motionStyle: "smooth"; property bool autoUpdate: false; property string updateChannel: "stable"; property int motionRevision: 0; property real trackpadSpeed: 1.6; property bool wispMotion: true; property bool hideUnavailableAccounts: false; property bool hideApi: false }
    property bool hyprlandAvailable: Hyprland.eventSocketPath.length > 0
    property bool activeFullscreen: false
    property bool fullscreenKnown: false
    property bool fullscreenRefreshPending: false
    property bool canOpenDrawer: prefs.fullscreenOverride || !hyprlandAvailable || (fullscreenKnown && !activeFullscreen)
    function scheduleFullscreenRefresh() { fullscreenRefresh.restart() }
    Timer { id: fullscreenRefresh; interval: 70; repeat: false; onTriggered: {
        if (!root.hyprlandAvailable) { root.activeFullscreen = false; root.fullscreenKnown = true; return }
        if (fullscreenReader.running) { root.fullscreenRefreshPending = true; return }
        fullscreenReader.running = true
    } }
    Process {
        id: fullscreenReader
        command: ["hyprctl", "-j", "activewindow"]
        stdout: StdioCollector { onStreamFinished: {
            try { root.activeFullscreen = Number(JSON.parse(text).fullscreen) > 0; root.fullscreenKnown = true }
            catch(e) { root.activeFullscreen = false; root.fullscreenKnown = false }
        } }
        onExited: if (root.fullscreenRefreshPending) { root.fullscreenRefreshPending = false; root.scheduleFullscreenRefresh() }
    }
    Connections {
        target: root.hyprlandAvailable ? Hyprland : null
        function onActiveToplevelChanged() { root.scheduleFullscreenRefresh() }
        function onRawEvent(event) {
            if (["fullscreen","activewindowv2","workspace","focusedmon","openwindow","closewindow"].includes(event.name)) root.scheduleFullscreenRefresh()
        }
    }
    onHyprlandAvailableChanged: if (hyprlandAvailable) scheduleFullscreenRefresh()
    onCanOpenDrawerChanged: if (!canOpenDrawer) hide()
    function loadPalette(text) {
        try { let data = JSON.parse(text); let raw = data.colours || data.colors || data; let p = {}; for (let k in raw) { let v = raw[k]; if (typeof v === "string" && /^#?[0-9a-fA-F]{6}$/.test(v)) { let key = k.replace(/^m3/, ""); key = key.charAt(0).toLowerCase() + key.slice(1); key = key.replace(/[ _-]([a-z])/g, (_, x) => x.toUpperCase()); p[key] = v.startsWith("#") ? v : "#" + v } } root.schemeMode = String(data.mode || "dark").toLowerCase(); root.palette = p } catch(e) { root.palette = {}; root.schemeMode = "dark" }
    }
    property string schemePath: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/caelestia/scheme.json"
    Process { id: colors; command: ["cat", root.schemePath]; stdout: StdioCollector { onStreamFinished: root.loadPalette(text) } }
    Timer { interval: 2000; running: true; repeat: true; triggeredOnStart: true; onTriggered: if (!colors.running) colors.running = true }
    function logo(provider) {
        let s = String(provider || "").toLowerCase().replace(/[^a-z0-9]/g, "")
        if (s.includes("codex")) return "codex"
        if (s.includes("claude") || s === "anthropic") return "claude"
        if (s.includes("grok") || s === "xai") return "grok"
        if (s.includes("opencode")) return "opencode"
        if (s === "pi" || s === "piai") return "pi"
        if (s.includes("openrouter")) return "openrouter"
        if (s.includes("deepseek")) return "deepseek"
        return /^[a-z0-9]{1,64}$/.test(s) ? s : ""
    }
    function accountStatus(account) {
        switch (account.status) {
        case "ok": return "Available"
        case "api_key": return "This API key doesn't expose usage limits."
        case "login_required": return "Sign in again in " + account.provider
        case "unsupported": return "Quota usage is unavailable for this sign-in"
        case "rate_limited": return "Provider rate limit reached. Waiting to retry."
        case "forbidden": return "Provider access restricted"
        case "no_allowance": return "No Go allowance or Console budget reported"
        case "free_available": return "Free models enabled. Remaining free limits aren't reported."
        case "free_unavailable": return "No free models enabled in OpenCode"
        case "unavailable": return "Quota usage unavailable"
        case "stale": return "Offline · last known quota"
        default: return String(account.status || "")
        }
    }

    function tone(key, fallback) { return activePalette[key] || fallback }
    property color surface: tone("surface", lightTheme ? "#ffffff" : "#000000")
    property color cardColor: tone("surfaceContainer", lightTheme ? "#ececec" : "#171717")
    property color buttonColor: tone("primaryContainer", lightTheme ? "#e1e1e1" : "#292929")
    property color outline: tone("outlineVariant", lightTheme ? "#c7c7c7" : "#282828")
    property color track: tone("surfaceContainerHighest", lightTheme ? "#dddddd" : "#333333")
    property color primary: tone("primary", lightTheme ? "#000000" : "#ffffff")
    property color foreground: tone("onSurface", lightTheme ? "#171717" : "#ffffff")
    property color muted: tone("onSurfaceVariant", lightTheme ? "#555555" : "#bdbdbd")
    property color iconColor: lightTheme ? "#000000" : "#ffffff"
    component ProviderIcon: Item {
        id: glyph
        property string name: ""
        // First-party provider marks have their own namespace; never reuse legacy provider SVGs.
        Image {
            id: mono
            anchors.centerIn: parent
            // The upstream Blossom SVG has its own generous clear space. Keep
            // the original artboard; size its image to match other visible marks.
            width: parent.width * ((glyph.name === "codex" || glyph.name === "openai") ? 1.55 : 1)
            height: parent.height * ((glyph.name === "codex" || glyph.name === "openai") ? 1.55 : 1)
            source: glyph.name === "settings" ? Qt.resolvedUrl("icons/settings" + (root.lightTheme ? "-black.png" : "-white.png")) : glyph.name ? root.brandSource(glyph.name) : ""
            mipmap: true
            smooth: true
            sourceSize.width: 192
            sourceSize.height: 192
            fillMode: Image.PreserveAspectFit
            visible: status === Image.Ready
        }
    }
    component LoadingIndicator: Item {
        id: loadingIndicator
        property bool active: false
        property bool animating: active && visible && (root.opened || root.settingsOpen) && prefs.motionStyle !== "reduced"
        implicitWidth: 14; implicitHeight: 14
        visible: active
        Accessible.ignored: true
        Shape {
            anchors.fill: parent; preferredRendererType: Shape.CurveRenderer
            rotation: 0
            NumberAnimation on rotation { running: loadingIndicator.animating; from: 0; to: 360; duration: Math.max(650,root.motionDuration(3)); loops: Animation.Infinite }
            ShapePath { fillColor: "transparent"; strokeColor: root.primary; strokeWidth: 2; capStyle: ShapePath.RoundCap
                PathAngleArc { centerX: loadingIndicator.width/2; centerY: loadingIndicator.height/2; radiusX: Math.max(1,loadingIndicator.width/2-2); radiusY: Math.max(1,loadingIndicator.height/2-2); startAngle: -90; sweepAngle: 270 }
            }
        }
    }
    component LoadingStatus: RowLayout {
        property bool active: false
        property string text: ""
        Accessible.role: Accessible.StaticText
        Accessible.name: text
        spacing: 7
        LoadingIndicator { active: parent.active; visible: active; Layout.preferredWidth: 13; Layout.preferredHeight: 13 }
        MText { text: parent.text; color: root.muted; font.pixelSize: 10; Layout.fillWidth: true; elide: Text.ElideRight }
    }
    component SkeletonLine: Rectangle {
        id: skeleton
        implicitWidth: 100; implicitHeight: 12; radius: Math.min(6,height/2); color: root.track
        opacity: 0.6; Accessible.ignored: true
        SequentialAnimation on opacity {
            running: skeleton.visible && (root.opened || root.settingsOpen) && prefs.motionStyle !== "reduced"
            loops: Animation.Infinite
            NumberAnimation { from: 0.35; to: 0.8; duration: Math.max(600,root.motionDuration(2.6)); easing.type: Easing.InOutSine }
            NumberAnimation { from: 0.8; to: 0.35; duration: Math.max(600,root.motionDuration(2.6)); easing.type: Easing.InOutSine }
        }
    }
    component MText: Text { font.family: root.sans; color: root.foreground; font.pixelSize: 14; renderType: Text.QtRendering }
    component AnimatedUsageValue: Item {
        id: valueDisplay
        property real amount: 0
        property bool available: false
        property bool loading: false
        property bool money: false
        property bool costComplete: true
        property bool costEstimated: false
        property bool moneyFixed: false
        property string label: ""
        property string prefix: ""
        property string suffix: ""
        property string emptyText: "-"
        property int fontPixelSize: 31
        property int fontWeight: Font.DemiBold
        property real letterSpacing: -0.7
        property string fontFamily: root.sans
        property color textColor: root.foreground
        property int horizontalAlignment: Text.AlignLeft
        property int fontSizeMode: Text.FixedSize
        property real minimumPixelSize: 8
        property real phase: 0
        readonly property bool activeSurface: root.opened || root.settingsOpen
        readonly property real loadingProgress: waveShape.value
        readonly property real numberProgress: numberReveal.value
        readonly property string displayedValue: {
            if (!available) return emptyText
            let animatedAmount=amountMotion.value*numberReveal.value
            let value=money ? moneyFixed ? "$"+animatedAmount.toFixed(2) : root.analyticsCostText(animatedAmount,true) : root.countText(Math.round(animatedAmount))
            return prefix + (money && costEstimated ? "Est. " : "") + value + (money && !costComplete ? "+" : "") + suffix
        }
        implicitHeight: 42
        Accessible.role: Accessible.StaticText
        Accessible.name: label + " " + (loading ? "Loading" : displayedValue)
        MotionValue { id: waveShape; targetValue: valueDisplay.activeSurface && valueDisplay.loading ? 1 : 0; dataMotion: true; factor: 0.8 }
        MotionValue { id: numberReveal; targetValue: valueDisplay.activeSurface && !valueDisplay.loading ? 1 : 0; dataMotion: true; animateInitial: true; factor: 0.8 }
        MotionValue { id: amountMotion; targetValue: valueDisplay.available ? valueDisplay.amount : 0; dataMotion: true }
        NumberAnimation on phase {
            from: 0; to: Math.PI*2; duration: 1000; loops: Animation.Infinite
            running: valueDisplay.loading && valueDisplay.activeSurface && valueDisplay.visible && prefs.motionStyle !== "reduced"
        }
        Canvas {
            id: valueWave
            width: Math.min(54,Math.max(1,valueDisplay.width)); height: parent.height
            x: (valueDisplay.width-width)*(valueDisplay.horizontalAlignment === Text.AlignRight ? 1 : valueDisplay.horizontalAlignment === Text.AlignHCenter ? 0.5 : 0)-8*numberReveal.value
            opacity: 1-root.smooth(numberReveal.value/0.65)
            visible: opacity > 0
            property real phase: valueDisplay.phase
            property real shape: waveShape.value
            property color ink: root.foreground
            property bool reduced: prefs.motionStyle === "reduced"
            onPhaseChanged: requestPaint()
            onShapeChanged: requestPaint()
            onInkChanged: requestPaint()
            onReducedChanged: requestPaint()
            onPaint: {
                let c=getContext("2d"); c.reset()
                let length=14+34*shape
                let amplitude=reduced ? 0 : 4.5*shape
                c.strokeStyle=ink; c.lineWidth=2.5; c.lineCap="round"
                c.beginPath()
                for (let i=0;i<=48;i++) {
                    let t=i/48
                    let y=height*0.53+amplitude*Math.sin(t*Math.PI*4-phase)*Math.sin(t*Math.PI)
                    if (i===0) c.moveTo(1,y)
                    else c.lineTo(1+t*length,y)
                }
                c.stroke()
            }
        }
        MText {
            anchors.fill: parent
            text: valueDisplay.displayedValue
            opacity: root.smooth((numberReveal.value-0.35)/0.65)
            visible: opacity > 0
            transform: Translate { y: 8*(1-numberReveal.value) }
            color: valueDisplay.textColor
            font.family: valueDisplay.fontFamily; font.pixelSize: valueDisplay.fontPixelSize; font.weight: valueDisplay.fontWeight; font.letterSpacing: valueDisplay.letterSpacing
            horizontalAlignment: valueDisplay.horizontalAlignment; verticalAlignment: Text.AlignVCenter
            minimumPixelSize: valueDisplay.minimumPixelSize; fontSizeMode: valueDisplay.fontSizeMode; wrapMode: Text.NoWrap; elide: Text.ElideRight
            Accessible.ignored: true
        }
    }
    component QuotaHint: ToolTip {
        id: hint
        popupType: Popup.Item
        delay: 240; timeout: 5000
        padding: 9
        implicitWidth: Math.min(280,implicitContentWidth + leftPadding + rightPadding)
        transformOrigin: Popup.Bottom
        contentItem: MText { text: hint.text; font.pixelSize: 11; color: root.foreground; wrapMode: Text.WordWrap; textFormat: Text.PlainText }
        background: Rectangle { color: root.track; radius: 10 }
        enter: Transition {
            ParallelAnimation {
                NumberAnimation { property: "opacity"; from: 0; to: 1; duration: root.controlDuration(); easing.type: Easing.OutCubic }
                NumberAnimation { property: "scale"; from: 0.96; to: 1; duration: root.controlDuration(); easing.type: Easing.OutCubic }
            }
        }
        exit: Transition {
            ParallelAnimation {
                NumberAnimation { property: "opacity"; to: 0; duration: root.controlDuration(); easing.type: Easing.InCubic }
                NumberAnimation { property: "scale"; to: 0.96; duration: root.controlDuration(); easing.type: Easing.InCubic }
            }
        }
    }
    // Feather-derived 24 px paths (MIT); see FEATHER-LICENSE.
    function iconPath(name) {
        switch (name) {
        case "Overview": return "M3 3h7v7H3z M14 3h7v7h-7z M3 14h7v7H3z M14 14h7v7h-7z"
        case "Appearance": return "M4 7h16 M4 17h16 M9 4v6 M15 14v6"
        case "Providers": return "M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2 M9 3a4 4 0 1 0 0 8a4 4 0 1 0 0-8 M22 21v-2a4 4 0 0 0-3-3.87 M16 3.13a4 4 0 0 1 0 7.75"
        case "Analytics": return "M3 3v18h18 M8 17v-4 M13 17V7 M18 17v-7"
        case "Behaviour": return "M4 6h16 M4 12h16 M4 18h16 M8 4v4 M16 10v4 M11 16v4"
        case "Shortcuts": return "M3 5h18v14H3z M7 9h.01 M11 9h.01 M15 9h.01 M7 13h.01 M11 13h.01 M15 13h.01 M8 16h8"
        case "Updates": return "M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4 M7 10l5 5 5-5 M12 15V3"
        case "About": return "M12 22a10 10 0 1 0 0-20a10 10 0 0 0 0 20 M12 11v6 M12 7h.01"
        case "refresh": return "M20 11a8 8 0 0 0-14.9-3 M4 4v5h5 M4 13a8 8 0 0 0 14.9 3 M20 20v-5h-5"
        case "settings": return "M12 8a4 4 0 1 0 0 8a4 4 0 0 0 0-8 M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 0 1-4 0v-.09a1.65 1.65 0 0 0-1-1.51 1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06A1.65 1.65 0 0 0 4.6 15a1.65 1.65 0 0 0-1.51-1H3a2 2 0 0 1 0-4h.09a1.65 1.65 0 0 0 1.51-1.08 1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06A1.65 1.65 0 0 0 9 4.6a1.65 1.65 0 0 0 1-1.51V3a2 2 0 0 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06A1.65 1.65 0 0 0 19.4 9a1.65 1.65 0 0 0 1.51 1H21a2 2 0 0 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z"
        default: return ""
        }
    }
    component LineIcon: Item {
        id: icon
        property string name: ""
        property color ink: root.foreground
        implicitWidth: 18; implicitHeight: 18
        Shape {
            anchors.centerIn: parent; width: 24; height: 24
            scale: Math.min(icon.width, icon.height) / 24
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeWidth: 1.75; strokeColor: icon.ink; fillColor: "transparent"
                capStyle: ShapePath.RoundCap; joinStyle: ShapePath.RoundJoin
                PathSvg { path: root.iconPath(icon.name) }
            }
        }
    }
    component HotspotGlyph: Item {
        id: glyph
        property string position: "top-left"
        property color ink: root.muted
        implicitWidth: 24; implicitHeight: 24
        Rectangle { x: 5; y: 5; width: 14; height: 11; radius: 2; color: "transparent"; border.width: 1.5; border.color: glyph.ink }
        Rectangle { x: 11; y: 16; width: 2; height: 3; color: glyph.ink }
        Rectangle { x: 8; y: 19; width: 8; height: 1.5; radius: 0.75; color: glyph.ink }
        Rectangle {
            width: 5; height: 5; radius: 2.5
            x: glyph.position.indexOf("left") >= 0 ? 2 : glyph.position.indexOf("right") >= 0 ? 17 : 9.5
            y: glyph.position.indexOf("top") >= 0 ? 2 : glyph.position.indexOf("bottom") >= 0 ? 14 : 8
            color: glyph.ink
        }
    }
    component HotspotChoice: Button {
        id: positionButton
        property string position: ""
        property bool selected: position !== "" && prefs.hotspot === position
        implicitWidth: 64; implicitHeight: 36
        enabled: position !== ""
        focusPolicy: Qt.StrongFocus; hoverEnabled: true
        checkable: true; autoExclusive: true; checked: selected
        Accessible.role: position === "" ? Accessible.StaticText : Accessible.RadioButton
        Accessible.name: position === "" ? "Screen" : "Activate from " + position.replace("center","centre").replace("-"," ")
        Accessible.checked: selected
        onClicked: if (position) prefs.hotspot = position
        background: Rectangle {
            radius: height/2
            color: positionButton.selected ? root.primary : positionButton.down || positionButton.hovered ? root.track : "transparent"
            border.width: positionButton.visualFocus ? 2 : 0; border.color: root.foreground
            Behavior on color { ColorAnimation { duration: root.controlDuration() } }
        }
        contentItem: Item {
            HotspotGlyph { anchors.centerIn: parent; visible: positionButton.position !== ""; position: positionButton.position; ink: positionButton.selected ? root.onAccent : root.muted }
            MText { anchors.centerIn: parent; visible: positionButton.position === ""; text: "SCREEN"; font.pixelSize: 11; color: root.muted }
        }
    }
    component MButton: Button {
        id: button
        property string glyph: "settings"
        property bool busy: false
        implicitWidth: 44; implicitHeight: 44
        enabled: !busy
        hoverEnabled: true; focusPolicy: Qt.StrongFocus
        Accessible.name: glyph === "refresh" ? "Refresh local view" : "Settings"
        contentItem: Item {
            LineIcon { anchors.centerIn: parent; width: 20; height: 20; name: button.glyph; visible: !button.busy }
            LoadingIndicator { anchors.centerIn: parent; width: 18; height: 18; active: button.busy }
        }
        background: Rectangle {
            radius: button.down ? 14 : button.hovered ? 16 : 22
            color: button.hovered ? root.track : root.buttonColor
            border.width: button.visualFocus ? 2 : 0; border.color: root.primary
            Behavior on radius { NumberAnimation { duration: root.controlDuration(); easing.type: Easing.OutCubic } }
            Behavior on color { ColorAnimation { duration: root.controlDuration() } }
        }
        ToolTip.visible: hovered; ToolTip.text: Accessible.name; ToolTip.delay: 450
    }
    component MSwitch: Switch {
        id: control
        property bool quietOutline: false
        implicitHeight: 36
        indicator: Rectangle {
            implicitWidth: 48; implicitHeight: 28
            x: control.leftPadding; y: (control.height - height) / 2
            radius: 14; color: control.checked ? root.primary : root.track
            border.width: control.visualFocus ? 2 : control.checked || control.quietOutline ? 0 : 1; border.color: control.visualFocus ? root.primary : root.outline
            Rectangle {
                id: switchThumb
                MotionValue { id: switchSpring; targetValue: control.checked ? 1 : 0; factor: 0.4 }
                property real slide: root.unit(switchSpring.value)
                width: 16 + 4 * slide; height: width; radius: width / 2
                anchors.verticalCenter: parent.verticalCenter
                x: 6 + (parent.width - width - 10) * slide
                color: control.checked ? root.onAccent : root.muted
            }
            Behavior on color { ColorAnimation { duration: root.controlDuration() } }
        }
    }
    component MSlider: Slider {
        id: control
        implicitWidth: 160; implicitHeight: 32
        background: Rectangle {
            x: control.leftPadding; y: (control.height - height) / 2
            width: control.availableWidth; height: 8; radius: 4; color: root.track
            Rectangle { width: parent.width * control.visualPosition; height: parent.height; radius: 4; color: root.primary }
        }
        handle: Rectangle {
            x: control.leftPadding + control.visualPosition * Math.max(0, control.availableWidth - width)
            y: (control.height - height) / 2
            implicitWidth: 16; implicitHeight: 24; radius: 8; color: root.primary
        }
    }
    property color danger: tone("error", lightTheme ? "#a52d2d" : "#ffffff")
    property color onPrimaryContainer: tone("onPrimaryContainer", root.foreground)
    function resetText(ts) {
        if (!ts) return "Reset unknown"
        let seconds = Math.max(0, Math.ceil((ts * 1000 - now) / 1000))
        if (!seconds) return "Reset due"
        let d = Math.floor(seconds / 86400), h = Math.floor(seconds / 3600) % 24, m = Math.floor(seconds / 60) % 60
        return "Resets in " + (d ? d + "d " : "") + (h ? h + "h " : "") + m + "m"
    }
    function show() { if (!canOpenDrawer) return; closeTimer.stop(); opened = true }
    function hide() { pinned = false; opened = false; closeTimer.stop() }
    Timer { id: closeTimer; interval: prefs.dismissDelay; onTriggered: if (!root.settingsOpen && !root.pinned && !drawerHover.hovered) root.hide() }
    Process {
        id: reader
        onExited: (code, status) => { if (code !== 0) { root.cacheReady=true; root.status="Cache unavailable" } }
        command: [Quickshell.env("HOME") + "/.local/bin/aether", "usage"]
        stdout: StdioCollector { onStreamFinished: {
            try { let data = JSON.parse(text); root.cacheReady = true; let snapshot = JSON.stringify(data.accounts || []); if (snapshot !== root.accountSnapshot) { root.accountSnapshot = snapshot; root.allAccounts = data.accounts || [] } root.status = data.updated ? "Updated " + Qt.formatTime(new Date(data.updated * 1000), "HH:mm") : "No cached data" }
            catch(e) { root.cacheReady = true; root.status = "Cache unavailable" }
        } }
    }
    Timer { interval: prefs.cacheSeconds * 1000; running: root.opened; repeat: true; triggeredOnStart: true; onTriggered: { root.now = Date.now(); if (!reader.running) reader.running = true } }
    Timer { interval: 1000; running: root.opened; repeat: true; onTriggered: root.now = Date.now() }
    IpcHandler {
        target: "dashboard"
        function settings(): void { if (root.settingsOpen) root.dismissAll(); else root.openSettings("") }
        function toggle(): void { if (root.settingsOpen) root.dismissAll(); else if (root.opened) root.hide(); else if (root.canOpenDrawer) { root.pinned = true; root.show() } }
        function isOpen(): bool { return root.opened }
        function canShow(): bool { return root.canOpenDrawer }
        function summary(): string {
            return JSON.stringify({viewMode:prefs.viewMode,colorScheme:prefs.colorScheme,fontChoice:prefs.fontChoice,motionRevision:prefs.motionRevision,hotspotRevision:prefs.hotspotRevision,opened:root.opened,settingsOpen:root.settingsOpen,hideUnavailable:prefs.hideUnavailableAccounts,usageReady:root.usageReady,visibleAccounts:root.accounts.length,totalAccounts:root.allAccounts.length,
                services:root.overviewAccountGroups.map(group => ({provider:group.provider,rows:group.rows.map(row => row.map(item => root.authLabel(item.account)))})),
                usageClients:root.overviewClients.map(client => ({provider:client.provider,tokens:client.totals.totalTokens,complete:client.totals.tokensComplete !== false}))})
        }
        function analytics(): void { root.openSettings("Analytics") }
        function refresh(): void { root.refreshView() }
        function dismiss(): void { root.dismissAll() }
        function shortcuts(): void { root.openSettings("Shortcuts") }
    }
    // Visual-only gradients, attached to the viewport rather than the moving
    // content item. Opacity tracks distance from each end, including short lists.
    // Use precise wheel deltas directly rather than queueing an animation for
    // each two-finger gesture. Handle mouse-classified precision input too.
    component PrecisionScroll: WheelHandler {
        required property Flickable viewport
        target: null
        acceptedDevices: PointerDevice.TouchPad | PointerDevice.Mouse
        orientation: Qt.Vertical
        blocking: true
        enabled: viewport.interactive && viewport.contentHeight > viewport.height
        onWheel: event => {
            let precise = event.pixelDelta.y !== 0
            let delta = precise ? event.pixelDelta.y * prefs.trackpadSpeed : event.angleDelta.y / 120 * 48
            if (delta === 0) return
            viewport.cancelFlick()
            let start = viewport.originY
            let end = start + Math.max(0, viewport.contentHeight - viewport.height)
            viewport.contentY = Math.max(start, Math.min(end, viewport.contentY - delta))
        }
    }
    // Monochrome vector trace of the approved spiral brand mark.
    // Original Wisp geometry; shared 18-second motion timing from docs/assets/branding.
    // Each visible instance has a local clock. Hidden instances stop entirely.
    component WispMark: Item {
        id: wisp
        implicitWidth: 28; implicitHeight: 28
        property bool animate: true
        property bool surfaceActive: root.settingsOpen
        property color ink: root.foreground
        property real phase: 0
        property bool moving: animate && visible && prefs.wispMotion && prefs.motionStyle !== "reduced" && surfaceActive
        readonly property var tracks: ({"drift":[[0,0],[18,0],[27,-3.4],[34,-1.5],[40,0],[63,0],[72,-3],[81,-1],[89,0],[100,0]],"sx":[[0,1],[19,1],[24,1.027],[28,0.975],[35,1.012],[39,1],[64,1],[69,1.02],[74,0.98],[82,1.008],[89,1],[100,1]],"sy":[[0,1],[19,1],[24,0.972],[28,1.035],[35,0.99],[39,1],[64,1],[69,0.98],[74,1.026],[82,0.993],[89,1],[100,1]],"blink":[[0,1],[11.9,1],[12.65,0.085],[13.05,0.085],[14,1],[33.9,1],[34.65,0.085],[35,0.085],[35.8,1],[54.2,1],[54.95,0.085],[55.35,0.085],[56.1,1],[85.2,1],[85.95,0.085],[86.35,0.085],[87.1,1],[100,1]],"curious":[[0,0],[43,0],[47,1],[51,1],[55,0],[100,0]],"happy":[[0,0],[67,0],[69,1],[78.8,1],[81,0],[100,0]],"glow":[[0,0],[24,0],[31,0.25],[41,0],[65,0],[74,0.42],[87,0],[100,0]]})
        function sample(points) {
            for (let i=1;i<points.length;i++) {
                if (phase <= points[i][0]) {
                    let t = root.smooth((phase-points[i-1][0])/(points[i][0]-points[i-1][0]))
                    return points[i-1][1] + (points[i][1]-points[i-1][1])*t
                }
            }
            return points[points.length-1][1]
        }
        function ellipse(x,y,rx,ry) {
            return "M"+x+" "+(y-ry)+"A"+rx+" "+ry+" 0 1 0 "+x+" "+(y+ry)+"A"+rx+" "+ry+" 0 1 0 "+x+" "+(y-ry)+"Z"
        }
        function smile(x) {
            return "M"+(x-4.6)+" 44.5Q"+x+" 36.8 "+(x+4.6)+" 44.5Q"+(x+5.8)+" 46.1 "+(x+3.1)+" 46.1Q"+x+" 40.7 "+(x-3.1)+" 46.1Q"+(x-5.8)+" 46.1 "+(x-4.6)+" 44.5Z"
        }
        readonly property real blink: sample(tracks.blink)
        readonly property real curious: sample(tracks.curious)
        readonly property real happy: sample(tracks.happy)
        readonly property real glow: sample(tracks.glow)
        readonly property string silhouette: "M48 10C68 10 82 25 82 43C82 57 75 65 64 71C58 74 54 78 53 86C47 82 44 77 44 71C35 79 24 77 17 69C10 60 11 47 15 35C20 20 32 10 48 10Z"
        readonly property string eyes: ellipse(35,43-.6*curious,5*(1+.08*curious),7*blink*(1+.12*curious)) + ellipse(57,43+.4*curious,5*(1-.05*curious),7*blink*(1-.22*curious))
        NumberAnimation on phase {
            running: wisp.moving; from: 0; to: 100; duration: 18000; loops: Animation.Infinite
        }
        onMovingChanged: if (!moving) phase = 0
        Item {
            anchors.centerIn: parent
            width: 96; height: 96
            scale: Math.min(wisp.width,wisp.height)/96
            Item {
                anchors.fill: parent
                transform: [
                    Translate { y: wisp.sample(wisp.tracks.drift) },
                    Scale { origin.x: 48; origin.y: 48; xScale: wisp.sample(wisp.tracks.sx); yScale: wisp.sample(wisp.tracks.sy) }
                ]
                // Subtle native halo approximation; no blur or compositor dependency.
                Shape {
                    anchors.fill: parent; scale: 1.09; opacity: wisp.glow*.22; visible: opacity>0
                    preferredRendererType: Shape.CurveRenderer
                    ShapePath { strokeWidth: -1; fillColor: wisp.ink; PathSvg { path: wisp.silhouette } }
                }
                Shape {
                    anchors.fill: parent; opacity: 1-wisp.happy; visible: opacity>0
                    preferredRendererType: Shape.CurveRenderer
                    ShapePath { strokeWidth: -1; fillColor: wisp.ink; fillRule: ShapePath.OddEvenFill; PathSvg { path: wisp.silhouette+wisp.eyes } }
                }
                Shape {
                    anchors.fill: parent; opacity: wisp.happy; visible: opacity>0
                    preferredRendererType: Shape.CurveRenderer
                    ShapePath { strokeWidth: -1; fillColor: wisp.ink; fillRule: ShapePath.OddEvenFill; PathSvg { path: wisp.silhouette+wisp.smile(35)+wisp.smile(57) } }
                }
            }
        }
    }
    component ScrollFade: Item {
        id: edge
        required property Flickable viewport
        property color shade: root.surface
        property real depth: Math.min(prefs.fadeDepth, height / 3)
        property real range: Math.max(0, viewport.contentHeight - viewport.height)
        property real distance: Math.max(0, Math.min(range, viewport.contentY - viewport.originY))
        property bool overflowing: prefs.edgeFades && range > 0.5 && depth > 0
        enabled: false
        z: 20
        Rectangle {
            anchors.left: parent.left; anchors.right: parent.right; anchors.top: parent.top
            height: edge.depth
            opacity: edge.overflowing ? root.smooth(edge.distance / Math.max(1, edge.depth)) : 0
            visible: opacity > 0
            gradient: Gradient {
                GradientStop { position: 0; color: edge.shade }
                GradientStop { position: 1; color: Qt.rgba(edge.shade.r, edge.shade.g, edge.shade.b, 0) }
            }
        }
        Rectangle {
            anchors.left: parent.left; anchors.right: parent.right; anchors.bottom: parent.bottom
            height: edge.depth
            opacity: edge.overflowing ? root.smooth((edge.range - edge.distance) / Math.max(1, edge.depth)) : 0
            visible: opacity > 0
            gradient: Gradient {
                GradientStop { position: 0; color: Qt.rgba(edge.shade.r, edge.shade.g, edge.shade.b, 0) }
                GradientStop { position: 1; color: edge.shade }
            }
        }
    }
    // One stable overlay. The mask is the union of the hotspot and
    // the final panel footprint; no per-frame Wayland input-mask updates.
    PanelWindow {
        id: drawer
        visible: true
        anchors {
            top: root.ay === 0
            bottom: root.ay === 1
            left: root.ax === 0
            right: root.ax === 1
        }
        implicitWidth: Math.min(prefs.layoutWidth + 12, screen ? screen.width : 372)
        implicitHeight: Math.min(780, screen ? screen.height : 780)
        color: "transparent"
        WlrLayershell.layer: WlrLayer.Overlay
        WlrLayershell.namespace: "aether-drawer"
        WlrLayershell.keyboardFocus: WlrKeyboardFocus.None
        exclusionMode: ExclusionMode.Ignore
        mask: Region { item: corner; Region { item: hitbox } }
        Item {
            id: corner
            x: (parent.width - width) * root.ax
            y: (parent.height - height) * root.ay
            width: prefs.hoverEnabled && !root.settingsOpen && root.canOpenDrawer ? prefs.hotspotSize : 0
            height: width
        }
        Item {
            id: hitbox
            x: (parent.width - width) * root.ax
            y: (parent.height - height) * root.ay
            width: root.opened ? drawer.width : 0
            height: root.opened ? Math.min(drawer.height, Math.max(root.naturalHeight, root.animatedHeight) + 12) : 0
        }
        HoverHandler {
            id: drawerHover
            onHoveredChanged: {
                if (hovered) {
                    closeTimer.stop()
                    if (!root.opened && prefs.hoverEnabled && !root.settingsOpen && root.canOpenDrawer) root.show()
                } else if (root.opened && !root.pinned) closeTimer.restart()
            }
        }
        Rectangle {
            id: body
            property real seed: Math.max(1,Math.min(prefs.hotspotSize,root.panelWidth,root.panelHeight))
            x: 6 + (drawer.width - 12 - width) * root.ax
            y: 6 + (drawer.height - 12 - height) * root.ay
            width: seed + (root.panelWidth - seed) * root.reveal
            height: seed + (root.panelHeight - seed) * root.reveal
            visible: root.opened || root.reveal > 0.0001
            enabled: root.opened
            radius: Math.min(24,width/2,height/2)
            color: root.surface
            transform: Scale {
                origin.x: body.width * root.ax; origin.y: body.height * root.ay
                xScale: 1 + root.drawerBounce(drawerSpring.value); yScale: xScale
            }

            clip: true
            // The content is always measured at the FINAL width. No text
            // reflow, scale, or layout resizing during the reveal.
            Flickable {
                id: scroll
                x: root.finalPanelX + 16 - body.x
                y: root.finalPanelY + 16 - body.y
                width: Math.max(1, drawer.width - 44)
                height: Math.max(1, root.panelHeight - 32)
                enabled: root.opened && root.reveal > 0.75
                interactive: enabled && contentHeight > height
                boundsBehavior: Flickable.StopAtBounds
                flickableDirection: Flickable.VerticalFlick
                synchronousDrag: true
                maximumFlickVelocity: 3500
                PrecisionScroll { viewport: scroll }
                contentWidth: width; contentHeight: content.implicitHeight
                clip: true
                ColumnLayout {
                    id: content
                    width: scroll.width; spacing: 12
                    RowLayout {
                        id: heading
                        opacity: root.stagger(0)
                        enabled: opacity > 0.5
                        transform: Translate { y: (1 - heading.opacity) * 4 }
                        Layout.fillWidth: true; spacing: 6
                        WispMark { Layout.preferredWidth: 28; Layout.preferredHeight: 28; surfaceActive: root.opened }
                        ColumnLayout {
                            Layout.fillWidth: true; Layout.minimumWidth: 0; spacing: 4
                            MText { text: "aether.ai"; font.pixelSize: 26; font.weight: Font.DemiBold; font.letterSpacing: -1; Layout.fillWidth: true; elide: Text.ElideRight }
                            MText { text: "AI resource monitor"; color: root.muted; font.pixelSize: 11; Layout.fillWidth: true; elide: Text.ElideRight }
                        }
                        MButton { implicitWidth: 36; implicitHeight: 36; glyph: "refresh"; busy: root.localDataLoading; Layout.alignment: Qt.AlignVCenter; onClicked: root.refreshView() }
                        MButton { implicitWidth: 36; implicitHeight: 36; Layout.alignment: Qt.AlignVCenter; onClicked: { root.settingsOpen = true; root.hide() } }
                    }
                    RowLayout {
                        id: sectionHeading
                        opacity: root.stagger(1)
                        transform: Translate { y: (1 - sectionHeading.opacity) * 4 }
                        Layout.fillWidth: true
                        MText { text: "ACCOUNTS · REMAINING QUOTA"; color: root.muted; font.pixelSize: 10; font.weight: Font.DemiBold; font.letterSpacing: 0.6; Layout.fillWidth: true }
                        MText { text: (root.monitorAccountCount < 10 ? "0" : "") + root.monitorAccountCount; color: root.muted; font.pixelSize: 12; font.family: root.monoFont }
                    }
                    LoadingStatus { Layout.fillWidth: true; visible: !root.cacheReady; active: root.cacheLoading; text: "Reading cached accounts…"; opacity: root.stagger(1) }
                    LoadingStatus { Layout.fillWidth: true; visible: root.cacheReady && !root.monitorAnalyticsReady; active: root.monitorAnalyticsLoading; text: root.monitorAnalyticsError || "Reading 24-hour local usage…"; opacity: root.stagger(1) }
                    MText { opacity: root.stagger(2); visible: root.cacheReady && root.monitorAnalyticsReady && root.monitorAccountCount === 0; text: prefs.hideApi && root.displayAccounts.length ? "No OAuth limits to show. Disable Hide API in Behaviour." : "No available accounts with limits or usage in the last 24 hours."; color: root.muted; wrapMode: Text.WordWrap; Layout.fillWidth: true }
                    Repeater {
                        model: root.drawerRows
                        delegate: GridLayout {
                            id: drawerRow
                            required property var modelData
                            Layout.fillWidth: true; columnSpacing: 10; rowSpacing: 10
                            columns: root.rings ? modelData.length : 1
                            uniformCellWidths: true; uniformCellHeights: true
                            Repeater {
                                model: drawerRow.modelData
                                delegate: Loader {
                                    id: accountLoader
                                    required property string modelData
                                    property var account: root.monitorAccounts.find(a => String(a.id) === modelData) || ({id:modelData,provider:"",name:"",windows:[]})
                                    property int accountIndex: root.drawerAccountIds.indexOf(modelData)
                                    Layout.fillWidth: true; Layout.fillHeight: true; Layout.minimumWidth: 0; Layout.preferredWidth: 1
                                    Layout.preferredHeight: item ? item.implicitHeight : 0
                                    sourceComponent: root.compactAccount(account) ? usageDelegate : root.rings ? ringDelegate : quotaDelegate
                                    Component { id: quotaDelegate; DrawerQuotaCard { modelData: accountLoader.account; index: accountLoader.accountIndex } }
                                    Component { id: ringDelegate; DrawerRingCard { modelData: accountLoader.modelData; index: accountLoader.accountIndex } }
                                    Component { id: usageDelegate; DrawerUsageCard { modelData: accountLoader.account; index: accountLoader.accountIndex } }
                                }
                            }
                        }
                    }
                    RowLayout {
                        id: footer
                        opacity: root.stagger(root.drawerStages.footer)
                        transform: Translate { y: (1 - footer.opacity) * 4 }
                        Layout.fillWidth: true; spacing: 6
                        LoadingIndicator { Layout.preferredWidth: 12; Layout.preferredHeight: 12; active: root.localDataLoading; visible: active }
                        Rectangle { visible: !root.localDataLoading; Layout.preferredWidth: 6; Layout.preferredHeight: 6; radius: 3; color: root.muted }
                        MText { text: root.localDataLoading ? root.loadingMessage : root.analyticsError ? "Usage refresh failed" : "Local cache"; color: root.muted; font.pixelSize: 10; Layout.fillWidth: true; elide: Text.ElideRight }
                        Item { Layout.fillWidth: true }
                        MText { text: root.status; color: root.muted; font.pixelSize: 11; elide: Text.ElideRight; Layout.maximumWidth: scroll.width * 0.52 }
                    }
                }
            }
            ScrollFade { anchors.fill: scroll; viewport: scroll }
        }
    }
    component DrawerQuotaCard: Rectangle {
        id: accountCard
        required property var modelData
        required property int index
        objectName: "drawer-account-" + (typeof modelData === "string" ? modelData : modelData.id)
        property int revealStage: root.drawerStages.accounts[index] || 2
        property int detailStage: revealStage + 2 + (modelData.status !== "ok" ? 1 : 0)
        opacity: root.stagger(revealStage)
        transform: Translate { y: (1 - accountCard.opacity) * 4 }
        Layout.fillWidth: true
        implicitHeight: card.implicitHeight + 28
        radius: prefs.cardRadius; color: root.cardColor
        ColumnLayout {
            id: card
            anchors.left: parent.left; anchors.right: parent.right; anchors.top: parent.top; anchors.margins: 14
            spacing: 12
            RowLayout {
                id: accountHeading
                opacity: root.stagger(accountCard.revealStage + 1)
                transform: Translate { y: (1 - accountHeading.opacity) * 4 }
                Layout.fillWidth: true; spacing: 6
                Rectangle {
                    Layout.preferredWidth: 36; Layout.preferredHeight: 36
                    radius: 13; color: root.buttonColor
                    ProviderIcon { anchors.centerIn: parent; width: 20; height: 20; name: root.logo(accountCard.modelData.provider) }
                }
                ColumnLayout {
                    Layout.fillWidth: true; Layout.minimumWidth: 0; spacing: 3
                    MText { text: accountCard.modelData.provider; font.weight: Font.DemiBold; font.pixelSize: 15; Layout.fillWidth: true; elide: Text.ElideRight }
                    MText { text: accountCard.modelData.name; color: root.muted; font.pixelSize: 11; Layout.fillWidth: true; elide: Text.ElideRight }
                }
            }
            MText { opacity: root.stagger(accountCard.revealStage + 2); visible: accountCard.modelData.status !== "ok"; text: root.accountStatus(accountCard.modelData); color: root.danger; font.pixelSize: 12; wrapMode: Text.WordWrap; Layout.fillWidth: true }
            Repeater {
                model: root.monitorWindows(accountCard.modelData)
                delegate: ColumnLayout {
                    required property var modelData
                    id: quota
                    property bool known: modelData.remaining !== null && modelData.remaining !== undefined && isFinite(Number(modelData.remaining))
                    property real remaining: known ? Math.max(0, Math.min(100, Number(modelData.remaining))) : 0
                    property color indicator: known && remaining < 20 ? root.danger : root.primary
                    required property int index
                    opacity: root.stagger(accountCard.detailStage + index)
                    transform: Translate { y: (1 - quota.opacity) * 4 }
                    MotionValue { id: quotaFill; targetValue: root.opened && quota.opacity > 0.15 ? 1 : 0; dataMotion: true; animateInitial: quota.opacity < 1; factor: 0.75; curve: Easing.InOutCubic }
                    Layout.fillWidth: true; spacing: 6
                    RowLayout {
                        Layout.fillWidth: true; spacing: 6
                        MText { text: root.windowLabel(quota.modelData); font.pixelSize: 12; font.weight: Font.Medium; Layout.fillWidth: true }
                        AnimatedUsageValue { amount: root.windowAmount(quota.modelData); available: root.windowHasValue(quota.modelData); loading: !root.cacheReady; money: root.windowIsMoney(quota.modelData); moneyFixed: true; suffix: root.windowIsMoney(quota.modelData) ? " left" : "%"; emptyText: "—"; label: root.windowLabel(quota.modelData); textColor: quota.indicator; fontFamily: root.monoFont; fontPixelSize: 17; horizontalAlignment: Text.AlignRight; Layout.alignment: Qt.AlignRight }
                    }
                    Rectangle {
                        Layout.fillWidth: true; implicitHeight: 6; radius: 3; color: root.track
                        Rectangle { property real displayedQuota: quota.remaining; Behavior on displayedQuota { NumberAnimation { duration: root.dataDuration(0.75); easing.type: Easing.InOutCubic } } width: parent.width * displayedQuota / 100 * quotaFill.value; height: parent.height; radius: Math.min(4, width / 2); color: quota.indicator }
                    }
                    MText { text: quota.known ? root.resetText(quota.modelData.reset) : "Quota unavailable"; color: root.muted; font.pixelSize: 11; Layout.fillWidth: true; elide: Text.ElideRight }
                }
            }
        }
    }
    component DrawerRingCard: Rectangle {
        id: ringCard
        required property var modelData
        required property int index
        property var account: root.monitorQuotaAccounts.find(a => String(a.id) === String(modelData)) || ({name:"",provider:"",windows:[],status:"ok"})
        objectName: "drawer-account-" + (typeof modelData === "string" ? modelData : modelData.id)
        property int revealStage: root.drawerStages.accounts[index] || 2
        property var session: root.windowFor(account, 300)
        property var week: root.windowFor(account, 10080)
        property real sessionLeft: root.remaining(session)
        property real weekLeft: root.remaining(week)
        property real sessionSweep: Math.max(0, sessionLeft)
        property real weekSweep: Math.max(0, weekLeft)
        Behavior on sessionSweep { enabled: root.opened && prefs.motionStyle !== "reduced"; NumberAnimation { duration: root.dataDuration(0.75); easing.type: Easing.Linear } }
        Behavior on weekSweep { enabled: root.opened && prefs.motionStyle !== "reduced"; NumberAnimation { duration: root.dataDuration(0.75); easing.type: Easing.Linear } }
        Layout.fillWidth: true
        Layout.minimumWidth: 0
        Layout.preferredWidth: 132
        implicitHeight: ringContent.implicitHeight + 20
        radius: prefs.cardRadius; color: root.cardColor
        opacity: root.stagger(revealStage)
        transform: Translate { y: (1 - ringCard.opacity) * 4 }
        ColumnLayout {
            id: ringContent
            anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right
            anchors.margins: 10; spacing: 4
            RowLayout {
                id: ringHeading
                opacity: root.stagger(ringCard.revealStage + 1)
                transform: Translate { y: (1 - ringHeading.opacity) * 4 }
                Layout.fillWidth: true; spacing: 6
                ProviderIcon { Layout.preferredWidth: 23; Layout.preferredHeight: 23; name: root.logo(ringCard.account.provider) }
                ColumnLayout {
                    Layout.fillWidth: true; Layout.minimumWidth: 0; spacing: 1
                    MText { Layout.fillWidth: true; elide: Text.ElideRight; text: ringCard.account.name; font.weight: Font.DemiBold; font.pixelSize: 12 }
                    MText { Layout.fillWidth: true; elide: Text.ElideRight; text: ringCard.account.provider; color: root.muted; font.pixelSize: 10 }
                }
            }
            Item {
                id: ringFace
                opacity: root.stagger(ringCard.revealStage + 2)
                // Never let the layout independently stretch the two axes.
                property real diameter: Math.max(1, Math.min(root.monitorQuotaAccounts.length === 1 ? 124 : 116, Math.floor(ringCard.width - 20)))
                property real strokeSize: diameter * 0.05
                property real outerRadius: diameter * 0.40
                property real innerRadius: diameter * (37 / 120)
                MotionValue { id: ringFill; targetValue: root.opened && ringFace.visible && ringFace.opacity > 0.15 ? 1 : 0; dataMotion: true; animateInitial: true; factor: 0.8; curve: Easing.Linear }
                property real drawProgress: ringFill.value
                implicitWidth: diameter
                implicitHeight: diameter
                Layout.alignment: Qt.AlignHCenter
                Layout.fillWidth: false
                Layout.fillHeight: false
                Layout.minimumWidth: diameter
                Layout.preferredWidth: diameter
                Layout.maximumWidth: diameter
                Layout.minimumHeight: diameter
                Layout.preferredHeight: diameter
                Layout.maximumHeight: diameter
                Shape {
                    anchors.fill: parent
                    preferredRendererType: Shape.CurveRenderer
                    ShapePath {
                        fillColor: "transparent"; strokeColor: root.track
                        strokeWidth: ringFace.strokeSize; capStyle: ShapePath.RoundCap
                        PathAngleArc { centerX: ringFace.diameter/2; centerY: ringFace.diameter/2; radiusX: ringFace.outerRadius; radiusY: ringFace.outerRadius; startAngle: 270; sweepAngle: 360 }
                    }
                    ShapePath {
                        fillColor: "transparent"; strokeColor: root.track
                        strokeWidth: ringFace.strokeSize; capStyle: ShapePath.RoundCap
                        PathAngleArc { centerX: ringFace.diameter/2; centerY: ringFace.diameter/2; radiusX: ringFace.innerRadius; radiusY: ringFace.innerRadius; startAngle: 270; sweepAngle: 360 }
                    }
                    ShapePath {
                        fillColor: "transparent"; strokeColor: ringCard.sessionSweep > 0 && ringFace.drawProgress > 0 ? root.sessionColor : "transparent"
                        strokeWidth: ringFace.strokeSize; capStyle: ShapePath.RoundCap
                        PathAngleArc { centerX: ringFace.diameter/2; centerY: ringFace.diameter/2; radiusX: ringFace.outerRadius; radiusY: ringFace.outerRadius; startAngle: 270; sweepAngle: 3.6 * ringCard.sessionSweep * ringFace.drawProgress }
                    }
                    ShapePath {
                        fillColor: "transparent"; strokeColor: ringCard.weekSweep > 0 && ringFace.drawProgress > 0 ? root.weeklyColor : "transparent"
                        strokeWidth: ringFace.strokeSize; capStyle: ShapePath.RoundCap
                        PathAngleArc { centerX: ringFace.diameter/2; centerY: ringFace.diameter/2; radiusX: ringFace.innerRadius; radiusY: ringFace.innerRadius; startAngle: 270; sweepAngle: 3.6 * ringCard.weekSweep * ringFace.drawProgress }
                    }
                }
                // Fit both lines inside the inner circle, including 100%,
                // wide user-selected fonts and narrow multi-account cards.
                Column {
                    id: weeklyCentre
                    anchors.centerIn: parent
                    width: Math.floor(ringFace.diameter * 0.43)
                    spacing: Math.max(1, Math.round(ringFace.diameter * 0.012))
                    HoverHandler { id: weeklyResetHover }
                    QuotaHint {
                        id: weeklyResetPeek
                        parent: weeklyCentre
                        visible: root.opened && weeklyResetHover.hovered && ringFace.opacity > 0.99
                        text: root.resetText(ringCard.week ? ringCard.week.reset : null)
                        x: (parent.width - width) / 2
                        y: -height - 8
                    }
                    AnimatedUsageValue {
                        width: parent.width; height: Math.max(1, Math.floor(ringFace.diameter * 0.19))
                        amount: Math.max(0,ringCard.weekLeft); available: ringCard.weekLeft >= 0; loading: !root.cacheReady
                        suffix: "%"; emptyText: "—"; label: "Weekly"; fontFamily: root.monoFont
                        fontPixelSize: Math.max(6, Math.floor(ringFace.diameter * 0.17)); minimumPixelSize: 4; fontSizeMode: Text.Fit
                        horizontalAlignment: Text.AlignHCenter
                    }
                    MText {
                        width: parent.width; height: Math.max(1, Math.floor(ringFace.diameter * 0.105))
                        horizontalAlignment: Text.AlignHCenter; verticalAlignment: Text.AlignVCenter
                        text: "Weekly"; font.pixelSize: Math.max(6, Math.floor(ringFace.diameter * 0.078))
                        minimumPixelSize: 4; fontSizeMode: Text.Fit; wrapMode: Text.NoWrap; color: root.muted
                    }
                }
            }
            // Align labels and values like the website preview; keep
            // reset text subordinate rather than splitting it into a third row.
            Repeater {
                model: [
                    { label: "Session", value: ringCard.sessionLeft, quota: ringCard.session, tint: root.sessionColor }
                ].concat(root.monitorWindows(ringCard.account).filter(w => Number(w.minutes) !== 300 && Number(w.minutes) !== 10080).map(w => ({label:root.windowLabel(w),value:root.remaining(w),quota:w,tint:root.weeklyColor})))
                delegate: RowLayout {
                    required property var modelData
                    required property int index
                    opacity: root.stagger(ringCard.revealStage + 3 + index)
                    Layout.fillWidth: true; spacing: 6
                    ColumnLayout {
                        Layout.fillWidth: true; Layout.minimumWidth: 0; spacing: 2
                        MText { Layout.fillWidth: true; text: modelData.label; color: root.muted; font.pixelSize: 11; elide: Text.ElideRight }
                        MText {
                            visible: modelData.quota !== null
                            Layout.fillWidth: true; font.pixelSize: 10; color: root.muted; elide: Text.ElideRight
                            text: root.resetText(modelData.quota ? modelData.quota.reset : null) + (modelData.quota && modelData.quota.shared ? " · Shared budget" : "")
                        }
                    }
                    AnimatedUsageValue {
                        amount: root.windowAmount(modelData.quota); available: root.windowHasValue(modelData.quota); loading: !root.cacheReady
                        money: root.windowIsMoney(modelData.quota); moneyFixed: true; suffix: root.windowIsMoney(modelData.quota) ? " left" : "%"
                        emptyText: "—"; label: modelData.label; textColor: modelData.tint; fontFamily: root.monoFont
                        fontPixelSize: 12; fontWeight: Font.DemiBold; horizontalAlignment: Text.AlignRight
                    }
                }
            }
            MText { opacity: root.stagger(ringCard.revealStage + 4 + root.monitorWindows(ringCard.account).filter(w => Number(w.minutes) !== 300 && Number(w.minutes) !== 10080).length); visible: ringCard.account.status !== "ok"; Layout.fillWidth: true; horizontalAlignment: Text.AlignHCenter; color: root.danger; font.pixelSize: 11; wrapMode: Text.WordWrap; text: root.accountStatus(ringCard.account) }
        }
    }
    component DrawerUsageCard: Rectangle {
        id: apiKeyCard
        required property var modelData
        required property int index
        objectName: "drawer-account-" + (typeof modelData === "string" ? modelData : modelData.id)
        property int revealStage: root.drawerStages.accounts[index] || 2
        Layout.fillWidth: true
        implicitHeight: compactContent.implicitHeight + 26
        radius: Math.min(18,prefs.cardRadius); color: root.cardColor
        opacity: root.stagger(revealStage)
        transform: Translate { y: (1 - apiKeyCard.opacity) * 4 }
        ColumnLayout {
            id: compactContent
            anchors.fill: parent; anchors.margins: 13
            spacing: 8
            RowLayout {
                id: apiKeyDetails
                Layout.fillWidth: true
                spacing: 7
                ProviderIcon {
                    Layout.preferredWidth: 22; Layout.preferredHeight: 22
                    name: root.logo(apiKeyCard.modelData.provider)
                    opacity: root.stagger(apiKeyCard.revealStage + 1)
                }
                ColumnLayout {
                    Layout.fillWidth: true; Layout.minimumWidth: 0; spacing: 3
                    opacity: root.stagger(apiKeyCard.revealStage + 1)
                    MText { text: apiKeyCard.width < 240 ? apiKeyCard.modelData.name : apiKeyCard.modelData.provider; font.pixelSize: 12; font.weight: Font.DemiBold; Layout.fillWidth: true; wrapMode: Text.Wrap; maximumLineCount: 2; elide: Text.ElideRight }
                    MText { text: apiKeyCard.width < 240 ? apiKeyCard.modelData.provider + (apiKeyCard.modelData.authKind === "free" ? " · " + root.compactValue(apiKeyCard.modelData) : root.authLabel(apiKeyCard.modelData) ? " · " + root.authLabel(apiKeyCard.modelData) : "") : apiKeyCard.modelData.name; font.pixelSize: 10; color: root.muted; Layout.fillWidth: true; wrapMode: Text.WordWrap }
                }
                ColumnLayout {
                    spacing: 3; opacity: root.stagger(apiKeyCard.revealStage + 2)
                    MText { visible: apiKeyCard.width >= 240 && text.length > 0; text: root.compactTitle(apiKeyCard.modelData); font.pixelSize: 11; font.weight: Font.Medium; color: root.foreground; Layout.alignment: Qt.AlignRight }
                    MText { visible: apiKeyCard.width >= 240; text: root.compactValue(apiKeyCard.modelData); font.pixelSize: 10; color: root.muted; Layout.alignment: Qt.AlignRight }
                }
            }
            AccountUsageReading {
                visible: !root.monitorWindows(apiKeyCard.modelData).length && (!root.monitorAnalyticsReady || root.hasUsageData(root.monitorAccountUsage(apiKeyCard.modelData)))
                account: apiKeyCard.modelData; compact: true; monitor: true
                Layout.fillHeight: true
                opacity: root.stagger(apiKeyCard.revealStage + 2)
            }
            Repeater {
                model: root.monitorWindows(apiKeyCard.modelData)
                delegate: ColumnLayout {
                    required property var modelData
                    required property int index
                    Layout.fillWidth: true; spacing: 4
                    opacity: root.stagger(apiKeyCard.revealStage + 3 + index)
                    RowLayout {
                        Layout.fillWidth: true
                        MText { text: root.windowLabel(modelData); font.pixelSize: 11; Layout.fillWidth: true; elide: Text.ElideRight }
                        AnimatedUsageValue { amount: root.windowAmount(modelData); available: root.windowHasValue(modelData); loading: !root.cacheReady; money: root.windowIsMoney(modelData); moneyFixed: true; suffix: root.windowIsMoney(modelData) ? " left" : "%"; emptyText: "—"; label: root.windowLabel(modelData); fontFamily: root.monoFont; fontPixelSize: 11; horizontalAlignment: Text.AlignRight }
                    }
                    Rectangle { Layout.fillWidth: true; implicitHeight: 4; radius: 2; color: root.track
                        Rectangle { width: parent.width * Math.max(0,root.remaining(modelData))/100; height: parent.height; radius: 2; color: root.primary }
                    }
                    MText { text: root.resetText(modelData.reset) + (modelData.shared ? " · Shared budget" : ""); font.pixelSize: 10; color: root.muted; Layout.fillWidth: true; elide: Text.ElideRight }
                }
            }
        }
        HoverHandler { id: compactHover }
        QuotaHint { parent: apiKeyCard; visible: root.opened && compactHover.hovered && apiKeyCard.modelData.authKind === "free"; text: root.compactHint(apiKeyCard.modelData); y: -height - 8; x: (parent.width-width)/2 }
    }
    component Choice: Rectangle {
        id: choice
        property string label: ""
        property bool githubIcon: false
        property bool keyboardAccessible: false
        property bool selected: false
        property bool elevated: githubIcon
        signal chosen()
        activeFocusOnTab: keyboardAccessible
        Accessible.role: Accessible.Button
        Accessible.name: label
        Accessible.checkable: keyboardAccessible
        Accessible.checked: selected
        Accessible.onPressAction: choice.chosen()
        Keys.onReturnPressed: event => { if (keyboardAccessible) { choice.chosen(); event.accepted = true } }
        Keys.onSpacePressed: event => { if (keyboardAccessible) { choice.chosen(); event.accepted = true } }
        implicitWidth: Math.max(64, choiceText.implicitWidth + 28 + (githubIcon ? 24 : 0))
        implicitHeight: 36
        radius: 18
        color: "transparent"
        Rectangle {
            anchors.fill: parent; radius: choice.radius
            color: choice.selected ? root.primary : choiceMouse.pressed ? root.buttonColor : choiceMouse.containsMouse ? (choice.elevated ? root.buttonColor : root.track) : choice.elevated ? root.track : root.cardColor
            border.width: choice.activeFocus ? 2 : choice.elevated && !choice.selected ? 1 : 0
            border.color: choice.activeFocus || choiceMouse.containsMouse ? root.primary : root.outline
            Behavior on color { ColorAnimation { duration: root.controlDuration() } }
            Behavior on border.color { ColorAnimation { duration: root.controlDuration() } }
        }
        Row { anchors.centerIn: parent; spacing: 6
            GitHubMark { visible: choice.githubIcon; width: 17; height: 17; anchors.verticalCenter: parent.verticalCenter; ink: choice.selected ? root.onAccent : root.foreground }
            MText { id: choiceText; text: choice.label; color: choice.selected ? root.onAccent : root.foreground; font.pixelSize: 13; font.weight: Font.Medium; anchors.verticalCenter: parent.verticalCenter }
        }
        MouseArea { id: choiceMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: choice.chosen() }
    }
    component GitHubMark: Item {
        id: githubMark
        implicitWidth: 18; implicitHeight: 18
        property color ink: root.iconColor
        Shape {
            anchors.centerIn: parent; width: 24; height: 24; scale: Math.min(parent.width,parent.height)/24
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeColor: "transparent"; strokeWidth: -1; fillColor: githubMark.ink
                PathSvg { path: "M10.226 17.284c-2.965-.36-5.054-2.493-5.054-5.256 0-1.123.404-2.336 1.078-3.144-.292-.741-.247-2.314.09-2.965.898-.112 2.111.36 2.83 1.01.853-.269 1.752-.404 2.853-.404 1.1 0 1.999.135 2.807.382.696-.629 1.932-1.1 2.83-.988.315.606.36 2.179.067 2.942.72.854 1.101 2 1.101 3.167 0 2.763-2.089 4.852-5.098 5.234.763.494 1.28 1.572 1.28 2.807v2.336c0 .674.561 1.056 1.235.786 4.066-1.55 7.255-5.615 7.255-10.646C23.5 6.188 18.334 1 11.978 1 5.62 1 .5 6.188.5 12.545c0 4.986 3.167 9.12 7.435 10.669.606.225 1.19-.18 1.19-.786V20.63a2.9 2.9 0 0 1-1.078.224c-1.483 0-2.359-.808-2.987-2.313-.247-.607-.517-.966-1.034-1.033-.27-.023-.359-.135-.359-.27 0-.27.45-.471.898-.471.652 0 1.213.404 1.797 1.235.45.651.921.943 1.483.943.561 0 .92-.202 1.437-.719.382-.381.674-.718.944-.943" }
            }
        }
    }
    // Feather FiChevronDown: original 24x24 stroke geometry (MIT).
    component ChevronDown: Item {
        id: chevron
        property color ink: root.foreground
        implicitWidth: 18; implicitHeight: 18
        Shape {
            anchors.centerIn: parent
            width: 24; height: 24
            scale: Math.min(chevron.width,chevron.height)/24
            preferredRendererType: Shape.CurveRenderer
            ShapePath {
                strokeWidth: 2; strokeColor: chevron.ink
                fillColor: "transparent"; capStyle: ShapePath.RoundCap; joinStyle: ShapePath.RoundJoin
                PathSvg { path: "M6 9 L12 15 L18 9" }
            }
        }
    }
    component ThemeSwatch: Rectangle {
        id: swatch
        property var colors: ["#000000","#ffffff","#999999"]
        implicitWidth: 42; implicitHeight: 38
        radius: 10; color: colors[0]
        border.width: 1; border.color: Qt.rgba(0.5,0.5,0.5,0.6)
        Row {
            anchors.centerIn: parent; spacing: 3
            Repeater {
                model: swatch.colors.slice(1)
                delegate: Rectangle { required property string modelData; width: 11; height: 23; radius: 5.5; color: modelData }
            }
        }
    }
    component LiquidSelect: ComboBox {
        id: liquidSelect
        property var labelFor: function(value) { return String(value) }
        property bool fontPreview: false
        property bool themeGrid: false
        property bool prominent: false
        property var unavailableReason: function(i) { return "" }
        property bool prefersAbove: {
            // Scroll and resize changes invalidate the mapped position.
            let scrollY = pageScroll.contentY
            let panelH = settingsPanel.height
            let panelW = settingsPanel.width
            let p = mapToItem(null,0,0)
            let desired = Math.min(themeGrid ? 320 : 300,liquidPopup.fullHeight)
            let below = Math.max(0,panelH-p.y-height-14)
            let upper = Math.max(0,p.y-14)
            return below < desired && upper > below
        }
        implicitHeight: 44
        font.family: root.sans
        font.pixelSize: 13
        leftPadding: 14; rightPadding: 40
        hoverEnabled: true
        editable: false
        focusPolicy: Qt.TabFocus
        displayText: currentIndex < 0 ? "Select…" : labelFor(currentText)
        contentItem: MText {
            text: liquidSelect.displayText
            font.family: liquidSelect.fontPreview && root.installedFonts.includes(liquidSelect.currentText) ? liquidSelect.currentText : root.sans
            verticalAlignment: Text.AlignVCenter; elide: Text.ElideRight
            color: liquidSelect.enabled ? root.foreground : root.muted
        }
        background: Rectangle {
            radius: 16
            color: liquidSelect.down ? root.buttonColor : liquidSelect.hovered ? (liquidSelect.prominent ? root.buttonColor : root.track) : liquidSelect.prominent ? root.track : root.cardColor
            border.width: 1
            border.color: liquidSelect.visualFocus || liquidSelect.popup.visible ? root.primary : root.outline
            Behavior on color { ColorAnimation { duration: root.controlDuration() } }
            Behavior on border.color { ColorAnimation { duration: root.controlDuration() } }
        }
        indicator: ChevronDown {
            width: 19; height: 19
            x: liquidSelect.width-width-14; y: (liquidSelect.height-height)/2
            ink: liquidSelect.enabled ? root.foreground : root.muted
            rotation: liquidPopup.visible ? (liquidPopup.above ? 0 : 180) : (liquidSelect.prefersAbove ? 180 : 0)
            transformOrigin: Item.Center
            Behavior on rotation { NumberAnimation { duration: root.motionDuration(0.55); easing.type: Easing.InOutCubic } }
        }
        delegate: ItemDelegate {
            id: optionRow
            required property int index
            required property string modelData
            property bool chosen: liquidSelect.currentIndex === index
            property string reason: liquidSelect.unavailableReason(index)
            property bool unavailable: reason.length > 0
            enabled: !unavailable
            property bool over: !unavailable && (hovered || liquidSelect.highlightedIndex === index)
            HoverHandler { id: optionHover }
            ToolTip.visible: optionRow.unavailable && (optionHover.hovered || optionRow.hovered)
            ToolTip.delay: 450
            ToolTip.timeout: 12000
            ToolTip.text: optionRow.reason
            property var scheme: liquidSelect.themeGrid ? root.schemeChoices[index] : null
            hoverEnabled: true
            focusPolicy: Qt.NoFocus
            width: Math.max(1,liquidGrid.cellWidth-6)
            height: liquidGrid.cellHeight-6
            padding: 10
            highlighted: liquidSelect.highlightedIndex === index
            contentItem: RowLayout {
                spacing: 10
                opacity: optionRow.unavailable ? 0.45 : 1
                ThemeSwatch { visible: !!optionRow.scheme; colors: optionRow.scheme ? optionRow.scheme.swatch : ["#000000","#ffffff","#999999"] }
                ColumnLayout {
                    Layout.fillWidth: true; spacing: 3
                    MText {
                        Layout.fillWidth: true
                        text: liquidSelect.labelFor(optionRow.modelData)
                        font.family: liquidSelect.fontPreview && root.installedFonts.includes(optionRow.modelData) ? optionRow.modelData : root.sans
                        font.weight: optionRow.chosen ? Font.DemiBold : Font.Normal
                        color: root.foreground; verticalAlignment: Text.AlignVCenter; elide: Text.ElideRight
                    }
                    MText {
                        visible: !!optionRow.scheme; Layout.fillWidth: true
                        text: optionRow.scheme ? optionRow.scheme.note : ""
                        font.pixelSize: 10; color: root.muted; elide: Text.ElideRight
                    }
                }
                MText { visible: optionRow.unavailable || optionRow.chosen; text: optionRow.unavailable ? "!" : "✓"; font.weight: Font.DemiBold; font.pixelSize: 14; color: optionRow.unavailable ? root.muted : root.primary }
            }
            background: Rectangle {
                radius: 14
                color: optionRow.down ? root.buttonColor : optionRow.over ? root.track : optionRow.chosen ? root.buttonColor : liquidSelect.themeGrid ? root.surface : "transparent"
                border.width: optionRow.chosen || optionRow.over ? 1 : 0
                border.color: optionRow.chosen ? root.primary : root.outline
                Behavior on color { ColorAnimation { duration: root.controlDuration() } }
            }
        }
        popup: Popup {
            id: liquidPopup
            // Keep popups inside the existing layer-shell surface; no native popup window.
            popupType: Popup.Item
            property bool above: false
            property real menuSpaceHeight: Math.max(1,settingsPanel.height-28)
            property int columns: liquidSelect.themeGrid && width >= 340 ? 2 : 1
            property real cell: liquidSelect.themeGrid ? 72 : 44
            property real growth: 0
            property real shownContent: root.smooth((growth-0.12)/0.72)
            property real fullHeight: Math.ceil(liquidSelect.count/columns)*cell+12
            width: liquidSelect.width
            height: Math.max(1,Math.min(liquidSelect.themeGrid ? 320 : 300,fullHeight,menuSpaceHeight))
            y: above ? -height-6 : liquidSelect.height+6
            margins: 8
            padding: 6
            focus: true
            onAboutToShow: {
                if (root.activeDropdown && root.activeDropdown !== liquidPopup) root.activeDropdown.close()
                root.activeDropdown = liquidPopup
                let point = liquidSelect.mapToItem(null,0,0)
                let below = Math.max(0,settingsPanel.height-point.y-liquidSelect.height-14)
                let upper = Math.max(0,point.y-14)
                above = below < Math.min(liquidSelect.themeGrid ? 320 : 300,fullHeight) && upper > below
                menuSpaceHeight = above ? upper : below
            }
            onClosed: if (root.activeDropdown === liquidPopup) root.activeDropdown = null
            closePolicy: Popup.CloseOnEscape | Popup.CloseOnPressOutsideParent
            background: Item {
                Rectangle {
                    x: 0
                    y: liquidPopup.above ? parent.height-height : 0
                    width: Math.max(1,parent.width*liquidPopup.growth)
                    height: Math.max(1,parent.height*root.heightProgress(liquidPopup.growth))
                    radius: Math.min(20,width/2,height/2)
                    opacity: root.smooth(liquidPopup.growth/0.14)
                    color: root.cardColor; border.width: 1; border.color: root.outline
                }
            }
            contentItem: Item {
                id: dropdownContent
                Item {
                    x: 0
                    y: liquidPopup.above ? parent.height-height : 0
                    width: parent.width*liquidPopup.growth
                    height: parent.height*root.heightProgress(liquidPopup.growth)
                    clip: true
                    GridView {
                        id: liquidGrid
                        // Keep content at its final coordinates during clipping.
                        x: -parent.x; y: -parent.y
                        width: dropdownContent.width; height: dropdownContent.height
                        clip: true
                        opacity: liquidPopup.shownContent
                        // Do not toggle focus eligibility during the animation.
                        model: liquidSelect.delegateModel
                        currentIndex: liquidSelect.highlightedIndex
                        cellWidth: width/liquidPopup.columns
                        cellHeight: liquidPopup.cell
                        boundsBehavior: Flickable.StopAtBounds
                        PrecisionScroll { viewport: liquidGrid }
                        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
                    }
                }
            }
            enter: Transition {
                NumberAnimation { target: liquidPopup; property: "growth"; to: 1; duration: root.motionDuration(0.72); easing.type: Easing.InOutSine }
            }
            exit: Transition {
                NumberAnimation { target: liquidPopup; property: "growth"; to: 0; duration: root.motionDuration(0.56); easing.type: Easing.InOutSine }
            }
        }
    }
    component SectionTitle: MText { font.pixelSize: 18; font.weight: Font.DemiBold; Layout.fillWidth: true }
    component Description: MText { font.pixelSize: 13; color: root.muted; wrapMode: Text.WordWrap; Layout.fillWidth: true }
    component AccountUsageReading: ColumnLayout {
        id: accountReading
        required property var account
        property bool compact: false
        property bool monitor: false
        property bool narrow: compact && width < 220
        property bool dataReady: monitor ? root.monitorAnalyticsReady : root.usageReady
        property string dataError: monitor ? root.monitorAnalyticsError : root.analyticsError
        property var usage: monitor ? root.monitorAccountUsage(account) : root.accountUsage(account)
        Layout.fillWidth: true; spacing: 7
        GridLayout {
            id: accountUsageGrid
            property var totals: accountReading.usage.totals || ({})
            visible: !!accountReading.usage.available || !accountReading.dataReady
            columns: accountReading.narrow ? 1 : 2; Layout.fillWidth: true; Layout.fillHeight: accountReading.monitor; columnSpacing: 16; rowSpacing: accountReading.monitor ? 16 : 8
            Repeater {
                model: [
                    {amount:accountUsageGrid.totals.totalTokens,available:typeof accountUsageGrid.totals.totalTokens === "number",money:false,label:accountUsageGrid.totals.tokensComplete === false ? "Known tokens" : "Tokens"},
                    {amount:accountUsageGrid.totals.costUsd,available:typeof accountUsageGrid.totals.costUsd === "number",money:true,complete:accountUsageGrid.totals.costComplete !== false,estimated:accountUsageGrid.totals.costEstimated === true,label:root.usageCostLabel(accountUsageGrid.totals)}
                ]
                delegate: GridLayout {
                    required property var modelData
                    columns: 1; Layout.fillWidth: true; Layout.fillHeight: accountReading.monitor; columnSpacing: 6; rowSpacing: 4
                    Item { visible: accountReading.monitor; Layout.fillHeight: true }
                    AnimatedUsageValue {
                        Layout.fillWidth: true; implicitHeight: accountReading.monitor ? 38 : 32
                        amount: Number(modelData.amount || 0); available: modelData.available; loading: !accountReading.dataReady
                        money: modelData.money; costComplete: modelData.complete !== false; costEstimated: modelData.estimated === true
                        label: modelData.label; fontPixelSize: accountReading.monitor ? (accountReading.narrow ? 23 : 26) : accountReading.compact ? 22 : 24
                    }
                    MText { text: modelData.label; font.pixelSize: 11; color: root.muted; Layout.fillWidth: true }
                    Item { visible: accountReading.monitor; Layout.fillHeight: true }
                }
            }
        }
        MText {
            visible: !!accountReading.usage.available && !accountReading.monitor
            text: (accountReading.usage.periodDays===7 ? "Last 7 days" : root.usagePeriodText)+" · "+(accountReading.usage.scope || "Local usage")+(accountReading.account.provider === "Claude Code" && (accountReading.usage.totals || {}).tokensComplete === false ? " · input and cache only" : "")+(accountReading.usage.partial ? " · partial" : "")
            font.pixelSize: 10; color: root.muted; Layout.fillWidth: true; wrapMode: Text.WordWrap
        }
        MText {
            visible: !!accountReading.usage.available && accountReading.monitor
            text: "Last 24 hours · "+(accountReading.usage.scope || "Local usage")
            font.pixelSize: 10; color: root.muted; Layout.fillWidth: true; wrapMode: Text.WordWrap
        }
        MText {
            visible: !accountReading.usage.available && accountReading.dataReady
            text: accountReading.dataError ? "Local usage unavailable." : accountReading.monitor ? "No local usage recorded in the last 24 hours." : "No local usage recorded for this period."
            font.pixelSize: 11; color: root.muted; Layout.fillWidth: true; wrapMode: Text.WordWrap
        }
    }
    component OverviewAccountCard: Rectangle {
        id: overviewAccount
        required property var account
        required property var usage
        property bool sharedUsage: false
        property bool hasLimits: (account.windows || []).length>0
        property bool hasData: hasLimits || root.hasUsageData(usage)
        Layout.fillWidth: true; Layout.fillHeight: true
        implicitHeight: Math.max(sharedUsage ? 64 : hasLimits ? 140 : 88,overviewDetails.implicitHeight+24); radius: 18; color: root.cardColor
        ColumnLayout {
            id: overviewDetails
            anchors.fill: parent; anchors.margins: 12; spacing: 8
            RowLayout {
                Layout.fillWidth: true; spacing: 8
                ProviderIcon { name: root.logo(overviewAccount.account.provider); Layout.preferredWidth: 22; Layout.preferredHeight: 22 }
                MText { text: overviewAccount.account.name; font.weight: Font.Medium; font.pixelSize: 14; Layout.fillWidth: true; elide: Text.ElideRight }
                MText { text: root.authLabel(overviewAccount.account); color: root.muted; font.pixelSize: 10 }
            }
            MText {
                text: !root.usageReady ? root.accountSummary(overviewAccount.account) : !overviewAccount.hasData ? (overviewAccount.account.status === "login_required" ? "Sign in again for limits" : "No local usage or limits") : root.accountSummary(overviewAccount.account)
                font.pixelSize: 11; color: root.muted; Layout.fillWidth: true; wrapMode: Text.WordWrap
            }
            GridLayout {
                visible: overviewAccount.hasLimits; columns: overviewAccount.width>=220 ? 2 : 1
                Layout.fillWidth: true; columnSpacing: 14; rowSpacing: 9
                Repeater {
                    model: overviewAccount.account.windows || []
                    delegate: ColumnLayout {
                        required property var modelData
                        Layout.fillWidth: true; spacing: 5
                        RowLayout {
                            Layout.fillWidth: true
                            MText { text: modelData.minutes===300 ? "Session" : root.windowLabel(modelData); font.pixelSize: 11; color: root.muted; Layout.fillWidth: true; elide: Text.ElideRight }
                            AnimatedUsageValue { amount: root.windowAmount(modelData); available: root.windowHasValue(modelData); loading: !root.cacheReady; money: root.windowIsMoney(modelData); moneyFixed: true; suffix: root.windowIsMoney(modelData) ? " left" : "%"; emptyText: "—"; label: root.windowLabel(modelData); fontFamily: root.monoFont; fontPixelSize: 11; horizontalAlignment: Text.AlignRight }
                        }
                        Rectangle {
                            Layout.fillWidth: true; implicitHeight: 4; radius: 2; color: root.track
                            Rectangle { width: parent.width*Math.max(0,root.remaining(modelData))/100*root.pageDataProgress(3); height: parent.height; radius: 2; color: root.primary }
                        }
                        MText { text: root.resetText(modelData.reset); font.pixelSize: 10; color: root.muted; Layout.fillWidth: true; elide: Text.ElideRight }
                    }
                }
            }
            Item { Layout.fillHeight: true }
            AccountUsageReading { visible: !overviewAccount.sharedUsage && (root.hasUsageData(overviewAccount.usage) || !overviewAccount.hasLimits || !root.usageReady); account: overviewAccount.account; usage: overviewAccount.usage; compact: true }

        }
    }
    component OverviewAccountGroup: ColumnLayout {
        id: accountGroup
        required property var group
        property int revealIndex: 0
        Layout.fillWidth: true; Layout.alignment: Qt.AlignTop; spacing: 10
        RowLayout {
            Layout.fillWidth: true; spacing: 8
            ProviderIcon { name: root.logo(accountGroup.group.provider); Layout.preferredWidth: 24; Layout.preferredHeight: 24 }
            MText { text: accountGroup.group.provider; font.pixelSize: 17; font.weight: Font.DemiBold; Layout.fillWidth: true }
        }
        Repeater {
            model: accountGroup.group.sharedUsage
            delegate: ColumnLayout {
                required property var modelData
                Layout.fillWidth: true; spacing: 5
                RowLayout {
                    Layout.fillWidth: true
                    AnimatedUsageValue { amount: modelData.totals.totalTokens; available: typeof modelData.totals.totalTokens === "number"; label: "Tokens"; suffix: " tokens"; fontPixelSize: 17; fontWeight: Font.Medium; Layout.fillWidth: true }
                    AnimatedUsageValue { amount: Number(modelData.totals.costUsd || 0); available: typeof modelData.totals.costUsd === "number"; money: true; costComplete: modelData.totals.costComplete !== false; costEstimated: modelData.totals.costEstimated === true; label: root.usageCostLabel(modelData.totals); fontPixelSize: 17; horizontalAlignment: Text.AlignRight }
                }
                MText { text: modelData.scope+" · counted once"; font.pixelSize: 11; color: root.muted; Layout.fillWidth: true; wrapMode: Text.WordWrap }
            }
        }
        Repeater {
            model: accountGroup.group.rows
            delegate: GridLayout {
                id: accountRow
                required property var modelData
                required property int index
                opacity: root.pageStage(accountGroup.revealIndex + index + 4)
                transform: Translate { y: 8 * (1 - accountRow.opacity) }
                columns: accountGroup.width>=440 ? modelData.length : 1
                uniformCellWidths: true; uniformCellHeights: true
                Layout.fillWidth: true; columnSpacing: 12; rowSpacing: 12
                Repeater {
                    model: accountRow.modelData
                    delegate: OverviewAccountCard {
                        required property var modelData
                        account: modelData.account; usage: modelData.usage
                        sharedUsage: accountGroup.group.sharedKeys.includes(modelData.usage.sourceKey)
                    }
                }
            }
        }
    }

    component LinkRow: Rectangle {
        id: link
        property string label: ""
        property string url: ""
        property bool githubIcon: false
        Layout.fillWidth: true; implicitHeight: 48; radius: 14
        color: linkMouse.pressed ? root.buttonColor : linkMouse.containsMouse ? (link.githubIcon ? root.buttonColor : root.track) : link.githubIcon ? root.track : root.cardColor
        border.width: link.githubIcon ? 1 : 0; border.color: linkMouse.containsMouse ? root.primary : root.outline
        Behavior on color { ColorAnimation { duration: root.controlDuration() } }
        RowLayout { anchors.fill: parent; anchors.margins: 14
            GitHubMark { visible: link.githubIcon; Layout.preferredWidth: 18; Layout.preferredHeight: 18; ink: root.foreground }
            MText { text: link.label; Layout.fillWidth: true; font.weight: Font.Medium }
            MText { visible: !link.githubIcon; text: "↗"; color: root.muted }
        }
        MouseArea { id: linkMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: Qt.openUrlExternally(link.url) }
    }
    PanelWindow {
        id: settingsPanel
        visible: true
        mask: Region { width: root.settingsOpen ? settingsPanel.width : 0; height: root.settingsOpen ? settingsPanel.height : 0 }
        implicitWidth: Math.max(320, Math.min(1000, screen ? screen.width - 32 : 1000))
        implicitHeight: Math.max(300, Math.min(720, screen ? screen.height - 32 : 720))
        color: "transparent"
        exclusionMode: ExclusionMode.Ignore
        WlrLayershell.layer: WlrLayer.Top
        WlrLayershell.namespace: "aether-settings"
        WlrLayershell.keyboardFocus: root.settingsOpen ? WlrKeyboardFocus.OnDemand : WlrKeyboardFocus.None
        Rectangle {
            id: settingsBody
            anchors.centerIn: parent
            anchors.alignWhenCentered: false
            width: 40 + (settingsPanel.width-40)*root.settingsReveal
            height: 40 + (settingsPanel.height-40)*root.settingsReveal
            transform: Scale { origin.x: settingsBody.width/2; origin.y: settingsBody.height/2; xScale: 1+root.surfaceBounce(settingsSpring.value,settingsPanel.width,settingsPanel.height); yScale: xScale }
            radius: Math.min(30,width/2,height/2); color: root.surface

            clip: true
            opacity: root.smooth(settingsSpring.value / 0.14)
            visible: root.settingsOpen || settingsSpring.value > 0.0001
            enabled: root.settingsOpen
            // Local shortcuts are active only when the settings window has focus.
            Shortcut { sequence: "Escape"; context: Qt.WindowShortcut; enabled: root.settingsOpen && prefs.localShortcutsEnabled; autoRepeat: false; onActivated: root.dismissAll() }
            Shortcut { sequence: "Ctrl+1"; context: Qt.WindowShortcut; enabled: root.settingsOpen && prefs.localShortcutsEnabled; autoRepeat: false; onActivated: root.selectPage("Overview") }
            Shortcut { sequence: "Ctrl+2"; context: Qt.WindowShortcut; enabled: root.settingsOpen && prefs.localShortcutsEnabled; autoRepeat: false; onActivated: root.selectPage("Appearance") }
            Shortcut { sequence: "Ctrl+3"; context: Qt.WindowShortcut; enabled: root.settingsOpen && prefs.localShortcutsEnabled; autoRepeat: false; onActivated: root.selectPage("Providers") }
            Shortcut { sequence: "Ctrl+4"; context: Qt.WindowShortcut; enabled: root.settingsOpen && prefs.localShortcutsEnabled; autoRepeat: false; onActivated: root.selectPage("Analytics") }
            Shortcut { sequence: "Ctrl+5"; context: Qt.WindowShortcut; enabled: root.settingsOpen && prefs.localShortcutsEnabled; autoRepeat: false; onActivated: root.selectPage("Behaviour") }
            Shortcut { sequence: "Ctrl+6"; context: Qt.WindowShortcut; enabled: root.settingsOpen && prefs.localShortcutsEnabled; autoRepeat: false; onActivated: root.selectPage("Shortcuts") }
            Shortcut { sequence: "Ctrl+7"; context: Qt.WindowShortcut; enabled: root.settingsOpen && prefs.localShortcutsEnabled; autoRepeat: false; onActivated: root.selectPage("Updates") }
            Shortcut { sequence: "Ctrl+8"; context: Qt.WindowShortcut; enabled: root.settingsOpen && prefs.localShortcutsEnabled; autoRepeat: false; onActivated: root.selectPage("About") }
            Shortcut { sequence: "Ctrl+R"; context: Qt.WindowShortcut; enabled: root.settingsOpen && prefs.localShortcutsEnabled; autoRepeat: false; onActivated: root.refreshView() }
            RowLayout {
                anchors.centerIn: parent
                anchors.alignWhenCentered: false
                width: Math.max(1,settingsPanel.width-24); height: Math.max(1,settingsPanel.height-24)
                opacity: root.settingsContentReveal
                enabled: root.settingsOpen && opacity > 0.65
                spacing: 0
                Rectangle {
                    Layout.preferredWidth: settingsPanel.width < 680 ? 126 : 216
                    Layout.fillHeight: true
                    color: root.cardColor; radius: 24
                    ColumnLayout {
                        anchors.fill: parent; anchors.margins: 14; spacing: 8
                        RowLayout {
                            Layout.fillWidth: true; spacing: 8
                            WispMark { Layout.preferredWidth: 28; Layout.preferredHeight: 28; animate: root.settingsTab !== "About" }
                            MText { text: "aether.ai"; font.pixelSize: settingsPanel.width < 680 ? 16 : 26; font.weight: Font.DemiBold; font.letterSpacing: -0.9; Layout.fillWidth: true; elide: Text.ElideRight }
                        }
                        Description { text: "Control centre"; font.pixelSize: 11 }
                        Item { Layout.preferredHeight: 12 }
                        Item {
                            id: navigationTrack
                            property real rowHeight: Math.max(28, Math.min(44, (settingsPanel.height-190)/root.settingsPages.length-8))
                            Layout.fillWidth: true
                            Layout.preferredHeight: root.settingsPages.length * (rowHeight+8)-8
                            MotionValue { id: navSpring; targetValue: Math.max(0,root.settingsPages.indexOf(root.settingsTab))*(navigationTrack.rowHeight+8); factor: 0.55 }
                            Rectangle {
                                width: parent.width; height: navigationTrack.rowHeight; radius: height/2
                                y: Math.max(0,Math.min(parent.height-height,navSpring.value))
                                color: root.primary
                            }
                            Column {
                                anchors.fill: parent; spacing: 8
                                Repeater {
                                    model: root.settingsPages
                                    delegate: Button {
                                        id: navigationButton
                                        required property string modelData
                                        width: navigationTrack.width; height: navigationTrack.rowHeight
                                        leftPadding: 14; rightPadding: 14
                                        hoverEnabled: true; focusPolicy: Qt.StrongFocus
                                        Accessible.name: modelData
                                        onClicked: root.selectPage(modelData)
                                        background: Rectangle {
                                            radius: height/2
                                            color: root.settingsTab !== navigationButton.modelData && navigationButton.hovered ? root.track : "transparent"
                                            border.width: navigationButton.visualFocus ? 2 : 0; border.color: root.foreground
                                        }
                                        contentItem: RowLayout {
                                            spacing: 8
                                            LineIcon { name: navigationButton.modelData; visible: settingsPanel.width >= 680; Layout.preferredWidth: 16; Layout.preferredHeight: 16; ink: root.settingsTab === navigationButton.modelData ? root.onAccent : root.foreground }
                                            MText { text: navigationButton.modelData; color: root.settingsTab === navigationButton.modelData ? root.onAccent : root.foreground; font.weight: Font.Medium; font.pixelSize: 13; Layout.fillWidth: true }
                                        }
                                    }
                                }
                            }
                        }
                        Item { Layout.fillHeight: true }
                        Description { text: "MIT · v" + root.version; font.pixelSize: 11 }
                        Choice { label: "GitHub"; githubIcon: true; Layout.fillWidth: true; onChosen: Qt.openUrlExternally("https://github.com/maynkudu/aether-ai") }
                    }
                }
                ColumnLayout {
                    Layout.fillWidth: true; Layout.fillHeight: true; Layout.margins: 18; spacing: 16
                    RowLayout {
                        Layout.fillWidth: true
                        Item {
                            id: pageHeading
                            opacity: root.pageSwapOpacity
                            transform: Translate { x: root.pageSwapOffset }
                            property bool usagePage: ["Overview","Providers","Analytics"].includes(root.displayedSettingsTab)
                            Layout.fillWidth: true; implicitHeight: headingLabel.implicitHeight + (usagePage ? 22 : 0)
                            MText {
                                id: headingLabel; text: root.displayedSettingsTab; width: pageHeading.width
                                font.pixelSize: 31; font.weight: Font.DemiBold; font.letterSpacing: -1; elide: Text.ElideRight
                                opacity: root.pageStage(0)
                                transform: ItemGrowth { stage: root.pageStage(0) }
                            }
                            LoadingStatus { anchors.left: parent.left; anchors.right: parent.right; anchors.top: headingLabel.bottom; anchors.topMargin: 4; visible: pageHeading.usagePage; active: root.localDataLoading; text: root.loadingMessage; opacity: root.pageStage(0) }
                        }
                        Choice { label: "Done"; onChosen: root.settingsOpen = false }
                    }
                    Item {
                        id: pageViewport
                        opacity: root.pageSwapOpacity
                        transform: Translate { x: root.pageSwapOffset }
                        Layout.fillWidth: true; Layout.fillHeight: true
                        Flickable {
                        id: pageScroll
                        anchors.fill: pageViewport
                        clip: true; contentWidth: width; contentHeight: page.implicitHeight
                        boundsBehavior: Flickable.StopAtBounds
                        flickableDirection: Flickable.VerticalFlick
                        synchronousDrag: true
                        maximumFlickVelocity: 3500
                        PrecisionScroll { viewport: pageScroll; enabled: !root.activeDropdown && viewport.interactive && viewport.contentHeight > viewport.height }
                        ColumnLayout {
                            id: page
                            width: pageScroll.width; spacing: 16
                            ColumnLayout {
                                id: overviewPage
                                visible: root.displayedSettingsTab === "Overview"; Layout.fillWidth: true; spacing: 16
                                RowLayout {
                                    opacity: root.pageStage(1); Layout.fillWidth: true; spacing: 14
                                    WispMark { Layout.preferredWidth: 64; Layout.preferredHeight: 72; ink: root.primary }
                                    ColumnLayout {
                                        Layout.fillWidth: true; spacing: 5
                                        MText { text: root.overviewHeading; font.pixelSize: 23; font.weight: Font.DemiBold; Layout.fillWidth: true; wrapMode: Text.WordWrap }
                                        Description { text: root.quotaAccountCount+" reporting limits"+(root.usageReady ? " · "+root.overviewClients.length+" with local usage" : ""); font.pixelSize: 12 }
                                        MText { visible: root.attentionAccountCount>0; text: root.attentionAccountCount+" "+(root.attentionAccountCount===1?"account needs":"accounts need")+" attention"; color: root.primary; font.pixelSize: 12; Layout.fillWidth: true }
                                    }
                                }
                                Flow {
                                    Layout.fillWidth: true; spacing: 8; opacity: root.pageStage(2)
                                    Repeater { model: [{v:"1",n:"24 hours"},{v:"7",n:"7 days"},{v:"30",n:"30 days"},{v:"90",n:"90 days"}]
                                        delegate: Choice { required property var modelData; label: modelData.n; selected: root.analyticsPeriod===modelData.v; onChosen: root.analyticsPeriod=modelData.v }
                                    }
                                }
                                Rectangle {
                                    Layout.fillWidth: true; implicitHeight: overviewMetrics.implicitHeight+32
                                    radius: 22; color: root.cardColor; opacity: root.pageStage(3)
                                    ColumnLayout {
                                        id: overviewMetrics
                                        anchors.left: parent.left; anchors.right: parent.right; anchors.top: parent.top; anchors.margins: 16; spacing: 16
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 16
                                            ColumnLayout {
                                                Layout.fillWidth: true; spacing: 4
                                                Description { text: root.overviewTotals.tokensComplete ? "Tokens" : "Known tokens"; font.pixelSize: 12 }
                                                AnimatedUsageValue { Layout.fillWidth: true; implicitHeight: 46; amount: root.overviewTotals.totalTokens; fontPixelSize: 38; letterSpacing: -1; label: "Tokens"; emptyText: "—"; loading: !root.usageReady && !root.analyticsError; available: root.usageReady && root.overviewClients.length > 0 && typeof root.overviewTotals.totalTokens === "number" }
                                            }
                                            ColumnLayout {
                                                Layout.fillWidth: true; spacing: 4
                                                Description { text: root.usageCostLabel(root.overviewTotals); font.pixelSize: 12 }
                                                AnimatedUsageValue { Layout.fillWidth: true; implicitHeight: 46; amount: Number(root.overviewTotals.costUsd || 0); fontPixelSize: 32; letterSpacing: -1; label: "Usage cost"; money: true; costComplete: root.overviewTotals.costComplete !== false; costEstimated: root.overviewTotals.costEstimated === true; loading: !root.usageReady && !root.analyticsError; available: root.usageReady && root.overviewClients.length > 0 && typeof root.overviewTotals.costUsd === "number" }
                                            }
                                        }
                                        Flow {
                                            Layout.fillWidth: true; spacing: 14
                                            MText { opacity: root.usageReady ? 1 : 0; text: root.countText(root.overviewTotals.inputTokens)+" input"; font.pixelSize: 12; color: root.muted }
                                            MText { opacity: root.usageReady ? 1 : 0; text: root.overviewTotals.tokensComplete ? root.countText(root.overviewTotals.outputTokens)+" output" : "Output partly unavailable"; font.pixelSize: 12; color: root.muted }
                                            MText { opacity: root.usageReady ? 1 : 0; text: root.countText(root.overviewTotals.cachedInputTokens)+" cached"; font.pixelSize: 12; color: root.muted }
                                        }
                                        Description { visible: root.usageReady; text: root.overviewClients.length ? "Recorded and estimated costs. Not a bill." : "No local usage recorded for this period."; font.pixelSize: 11 }
                                    }
                                }
                                RowLayout {
                                    Layout.fillWidth: true
                                    SectionTitle { text: "Accounts" }
                                    Choice { label: "Usage details"; onChosen: root.selectPage("Analytics") }
                                }
                                Repeater {
                                    model: root.overviewAccountGroups
                                    delegate: OverviewAccountGroup {
                                        required property var modelData
                                        required property int index
                                        group: modelData; revealIndex: index
                                        opacity: root.pageStage(index+4)
                                        transform: Translate { y: 8 * (1 - root.pageStage(index+4)) }
                                    }
                                }
                                Description { visible: !root.accounts.length; text: "No visible accounts. Check provider preferences." }
                            }

                            ColumnLayout {
                                visible: root.displayedSettingsTab === "Appearance"; Layout.fillWidth: true; spacing: 14
                                SectionTitle { opacity: root.pageStage(1); transform: ItemGrowth { stage: root.pageStage(1) }
                                    text: "Dashboard" }
                                RowLayout { opacity: root.pageStage(2); transform: ItemGrowth { stage: root.pageStage(2) }
                                    Layout.fillWidth: true
                                    MText { text: "Layout"; Layout.fillWidth: true }
                                    LiquidSelect { Layout.preferredWidth: 180; model: ["Grid","Rings"]; currentIndex: prefs.viewMode === "rings" ? 1 : 0; onActivated: function(index) { prefs.viewMode = index === 1 ? "rings" : "grid" }}
                                }
                                SectionTitle { opacity: root.pageStage(3); transform: ItemGrowth { stage: root.pageStage(3) }
                                    text: "Colour scheme" }
                                Description { opacity: root.pageStage(4); transform: ItemGrowth { stage: root.pageStage(4) }
                                    text: "Choose a built-in palette or follow Caelestia. Mono is the default." }
                                RowLayout { opacity: root.pageStage(5); transform: ItemGrowth { stage: root.pageStage(5) }
                                    
                                    Layout.fillWidth: true; spacing: 12
                                    Rectangle {
                                        Layout.preferredWidth: 54; Layout.preferredHeight: 42; radius: 12; color: root.selectedScheme.swatch[0]
                                        border.width: 1; border.color: root.outline
                                        Row {
                                            anchors.centerIn: parent; spacing: 4
                                            Repeater { model: root.selectedScheme.swatch.slice(1); delegate: Rectangle { required property string modelData; width: 14; height: 24; radius: 7; color: modelData } }
                                        }
                                    }
                                    LiquidSelect {
                                        Layout.fillWidth: true
                                        id: schemeSelector
                                        themeGrid: true
                                        unavailableReason: function(i) { return root.schemeChoices[i] && root.schemeChoices[i].id === "caelestia" && !root.caelestiaAvailable ? root.caelestiaReason : "" }
                                        model: root.schemeChoices.map(x => x.name)
                                        currentIndex: Math.max(0,root.schemeChoices.findIndex(x => x.id === prefs.colorScheme))
                                        onActivated: function(index) { if (unavailableReason(index)) { currentIndex = Math.max(0,root.schemeChoices.findIndex(x => x.id === prefs.colorScheme)); return } prefs.colorScheme = root.schemeChoices[index].id }
                                    }
                                }
                                Description { opacity: root.pageStage(6); transform: ItemGrowth { stage: root.pageStage(6) }
                                    visible: !root.caelestiaAvailable; text: prefs.colorScheme === "caelestia" ? "Caelestia unavailable · using Mono. " + root.caelestiaReason : "Caelestia unavailable · requires a running shell and palette." }
                                RowLayout { opacity: root.pageStage(7); transform: ItemGrowth { stage: root.pageStage(7) }
                                    MText { text: "Drawer width · " + prefs.layoutWidth + " px"; Layout.fillWidth: true } MSlider { from: 360; to: 560; stepSize: 10; value: prefs.layoutWidth; onMoved: prefs.layoutWidth = Math.round(value) } }
                                RowLayout { opacity: root.pageStage(8); transform: ItemGrowth { stage: root.pageStage(8) }
                                    MText { text: "Card rounding · " + prefs.cardRadius + " px"; Layout.fillWidth: true } MSlider { from: 8; to: 32; stepSize: 2; value: prefs.cardRadius; onMoved: prefs.cardRadius = Math.round(value) } }
                                SectionTitle { opacity: root.pageStage(9); transform: ItemGrowth { stage: root.pageStage(9) }
                                    text: "Typography" }
                                Description { opacity: root.pageStage(10); transform: ItemGrowth { stage: root.pageStage(10) }
                                    text: "Choose the UI typeface. The dropdown lists installed families and the preview updates immediately." }
                                Rectangle { opacity: root.pageStage(11); transform: ItemGrowth { stage: root.pageStage(11) }
                                    
                                    Layout.fillWidth: true; implicitHeight: 94; radius: 20; color: root.cardColor
                                    ColumnLayout { anchors.fill: parent; anchors.margins: 16; spacing: 4
                                        MText { text: "Intelligence, within limits."; font.pixelSize: 24; font.weight: Font.DemiBold; Layout.fillWidth: true; elide: Text.ElideRight }
                                        Description { text: root.sans + " · Aa Bb Cc 0123456789"; font.pixelSize: 12 }
                                    }
                                }
                                LiquidSelect { opacity: root.pageStage(12); transform: ItemGrowth { stage: root.pageStage(12) }
                                    
                                    id: fontSelector
                                    Layout.fillWidth: true; fontPreview: true
                                    model: ["auto","Inter","Manrope","Montserrat","Poppins","DM Sans","Plus Jakarta Sans","Space Grotesk","Outfit","Sora","Figtree","Rubik","Noto Sans"].filter(n => n === "auto" || root.installedFonts.includes(n))
                                    labelFor: function(n) { return n === "auto" ? "Automatic" : n }
                                    currentIndex: Math.max(0,model.indexOf(prefs.fontChoice))
                                    onActivated: function(index) { prefs.fontChoice = model[index] }
                                }
                                Description { opacity: root.pageStage(13); transform: ItemGrowth { stage: root.pageStage(13) }
                                    text: "Install the curated font pack with bash install.sh --ui-only --fetch-fonts from the repository, then restart aether." }
                                SectionTitle { opacity: root.pageStage(14); transform: ItemGrowth { stage: root.pageStage(14) }
                                    text: "Scrolling" }
                                RowLayout { opacity: root.pageStage(15); transform: ItemGrowth { stage: root.pageStage(15) } MText { text: "Trackpad speed · " + prefs.trackpadSpeed.toFixed(1) + "×"; Layout.fillWidth: true } MSlider { from: 0.8; to: 3.0; stepSize: 0.1; value: prefs.trackpadSpeed; onMoved: prefs.trackpadSpeed = Math.round(value*10)/10 } }
                                RowLayout { opacity: root.pageStage(16); transform: ItemGrowth { stage: root.pageStage(16) }
                                    MText { text: "Scroll edge fades"; Layout.fillWidth: true } MSwitch { checked: prefs.edgeFades; onToggled: prefs.edgeFades = checked } }
                                RowLayout { opacity: root.pageStage(17); transform: ItemGrowth { stage: root.pageStage(17) }
                                    MText { text: "Fade depth · " + prefs.fadeDepth + " px"; Layout.fillWidth: true } MSlider { enabled: prefs.edgeFades; from: 12; to: 48; stepSize: 2; value: prefs.fadeDepth; onMoved: prefs.fadeDepth = Math.round(value) } }
                                SectionTitle { opacity: root.pageStage(18); transform: ItemGrowth { stage: root.pageStage(18) }
                                    text: "Motion" }
                                Description { opacity: root.pageStage(19); transform: ItemGrowth { stage: root.pageStage(19) }
                                    text: "Smooth uses gradual expansion and staggered reveals. Data fills have independent timing. Reduced disables animations." }
                                RowLayout { opacity: root.pageStage(20); transform: ItemGrowth { stage: root.pageStage(20) }
                                    
                                    Layout.fillWidth: true
                                    MText { text: "Motion style"; Layout.fillWidth: true }
                                    LiquidSelect { Layout.preferredWidth: 180; model: ["Smooth","Reduced"]; currentIndex: Math.max(0,["smooth","reduced"].indexOf(prefs.motionStyle)); onActivated: function(index) { prefs.motionStyle = ["smooth","reduced"][index] }}
                                }
                                RowLayout { opacity: root.pageStage(21); transform: ItemGrowth { stage: root.pageStage(21) } MText { text: "Animate Wisp"; Layout.fillWidth: true } MSwitch { checked: prefs.wispMotion; enabled: prefs.motionStyle !== "reduced"; onToggled: prefs.wispMotion = checked } }
                                Description { opacity: root.pageStage(22); transform: ItemGrowth { stage: root.pageStage(22) } text: "Wisp is aether.ai’s mascot. Reduced motion keeps Wisp still." }
                                RowLayout { opacity: root.pageStage(23); transform: ItemGrowth { stage: root.pageStage(23) }
                                    MText { text: "Stagger content reveal"; Layout.fillWidth: true } MSwitch { checked: prefs.staggerEnabled; onToggled: prefs.staggerEnabled = checked } }
                                RowLayout { opacity: root.pageStage(24); transform: ItemGrowth { stage: root.pageStage(24) }
                                    MText { text: "Interface motion · " + prefs.motionMs + " ms"; Layout.fillWidth: true } MSlider { from: 120; to: 1200; stepSize: 20; value: prefs.motionMs; onMoved: prefs.motionMs = Math.round(value) } }
                                RowLayout { opacity: root.pageStage(25); transform: ItemGrowth { stage: root.pageStage(25) } MText { text: "Data motion · " + prefs.dataMotionMs + " ms"; Layout.fillWidth: true } MSlider { from: 200; to: 2800; stepSize: 100; value: prefs.dataMotionMs; onMoved: prefs.dataMotionMs = Math.round(value) } }
                            }
                            ColumnLayout {
                                visible: root.displayedSettingsTab === "Providers"; Layout.fillWidth: true; spacing: 12
                                Description { opacity: root.pageStage(1); transform: ItemGrowth { stage: root.pageStage(1) }
                                    text: "Choose which providers and accounts appear in aether. These switches control visibility only; they do not disable accounts in T3 or stop backend polling." }
                                RowLayout {
                                    Layout.fillWidth: true
                                    MText { text: "Hide unavailable accounts"; Layout.fillWidth: true }
                                    MSwitch { quietOutline: true; checked: prefs.hideUnavailableAccounts; Accessible.name: "Hide unavailable accounts"; onToggled: { prefs.hideUnavailableAccounts=checked; prefs.sync() } }
                                }
                                Description { text: "Keep accounts with limits or recorded usage. All discovered accounts remain manageable below."; font.pixelSize: 11 }
                                Repeater {
                                    model: root.providerGroups
                                    delegate: Rectangle {
                                        id: providerRow
                                        required property var modelData
                                        required property int index
                                        property var matches: root.allAccounts.filter(a => root.logo(a.provider) === modelData.id)
                                        property bool shown: !root.hiddenProviders.includes(modelData.id)
                                        property bool groupHeader: !!modelData.header
                                        Layout.fillWidth: true; implicitHeight: groupHeader ? groupLabel.implicitHeight+14 : providerContent.implicitHeight + 32; radius: 22; color: groupHeader ? "transparent" : root.cardColor
                                        opacity: root.pageStage(index+2); transform: ItemGrowth { stage: root.pageStage(index+2) }
                                        ColumnLayout {
                                            id: groupLabel; visible: providerRow.groupHeader; anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right; spacing: 4
                                            SectionTitle { text: providerRow.groupHeader ? providerRow.modelData.name : "" }
                                            Description { text: providerRow.groupHeader ? providerRow.modelData.note : ""; font.pixelSize: 11 }
                                        }
                                        ColumnLayout {
                                            id: providerContent; visible: !providerRow.groupHeader; anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right; anchors.margins: 16; spacing: 12
                                            RowLayout { Layout.fillWidth: true; spacing: 12
                                                ProviderIcon { Layout.preferredWidth: 38; Layout.preferredHeight: 38; name: providerRow.modelData.id }
                                                ColumnLayout { Layout.fillWidth: true; spacing: 3
                                                    MText { text: providerRow.modelData.name; font.weight: Font.DemiBold; Layout.fillWidth: true }
                                                    Description { text: providerRow.matches.length ? providerRow.matches.filter(a => !root.hiddenAccounts.includes(String(a.id))).length + " of " + providerRow.matches.length + " accounts selected" : ["codex","claude","pi","opencode"].includes(providerRow.modelData.id) ? "No accounts discovered. Sign in through the client." : "Quota adapter unavailable"; font.pixelSize: 11 }
                                                }
                                                MSwitch { checked: !root.hiddenProviders.includes(providerRow.modelData.id); onToggled: root.setHidden("hiddenProviders", providerRow.modelData.id, !checked) }
                                            }
                                            MText {
                                                visible: providerRow.matches.length > 0
                                                text: "LINKED ACCOUNTS"; color: root.muted
                                                font.pixelSize: 10; font.weight: Font.DemiBold; font.letterSpacing: 1.0
                                                Layout.topMargin: 4
                                            }
                                            Repeater {
                                                model: providerRow.matches
                                                delegate: Rectangle {
                                                    id: accountRow
                                                    required property int index
                                                    required property var modelData
                                                    property bool shown: !root.hiddenAccounts.includes(String(modelData.id))
                                                    property real session: root.remaining(root.windowFor(modelData,300))
                                                    property real weekly: root.remaining(root.windowFor(modelData,10080))
                                                    Layout.fillWidth: true; implicitHeight: accountDetails.implicitHeight + 24
                                                    radius: 16; color: root.surface
                                                    opacity: (providerRow.shown ? 1 : 0.55)*root.pageStage(providerRow.index+3+index)
                                                    transform: ItemGrowth { stage: root.pageStage(providerRow.index+3+index) }
                                                    ColumnLayout {
                                                        id: accountDetails
                                                        anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right; anchors.margins: 12; spacing: 10
                                                        RowLayout {
                                                            Layout.fillWidth: true; spacing: 10
                                                            Rectangle {
                                                                Layout.preferredWidth: 36; Layout.preferredHeight: 36; radius: 12; color: root.buttonColor
                                                                ProviderIcon { anchors.centerIn: parent; width: 22; height: 22; name: root.logo(accountRow.modelData.provider) }
                                                            }
                                                            ColumnLayout {
                                                                Layout.fillWidth: true; spacing: 3
                                                                MText { text: accountRow.modelData.name || "Account"; font.weight: Font.DemiBold; Layout.fillWidth: true; elide: Text.ElideRight }
                                                                RowLayout {
                                                                    spacing: 5
                                                                    Rectangle { Layout.preferredWidth: 6; Layout.preferredHeight: 6; radius: 3; color: ["ok","free_available"].includes(accountRow.modelData.status) ? root.primary : accountRow.modelData.status === "stale" ? root.weeklyColor : root.danger }
                                                                    MText { text: !accountRow.shown || !providerRow.shown ? "Hidden" : accountRow.modelData.status === "ok" ? "Available" : accountRow.modelData.status === "stale" ? "Stale cache" : accountRow.modelData.authKind === "free" ? root.compactValue(accountRow.modelData) : root.accountSummary(accountRow.modelData); font.pixelSize: 11; color: root.muted }
                                                                }
                                                            }
                                                            MSwitch { enabled: providerRow.shown; checked: accountRow.shown; onToggled: root.setHidden("hiddenAccounts", String(accountRow.modelData.id), !checked) }
                                                        }
                                                        RowLayout {
                                                            visible: !!root.windowFor(accountRow.modelData,300) || !!root.windowFor(accountRow.modelData,10080)
                                                            Layout.fillWidth: true; spacing: 16
                                                            Repeater {
                                                                model: [{label:"Session",value:accountRow.session,tint:root.sessionColor},{label:"Weekly",value:accountRow.weekly,tint:root.weeklyColor}]
                                                                delegate: ColumnLayout {
                                                                    id: miniQuota
                                                                    required property var modelData
                                                                    Layout.fillWidth: true; spacing: 5
                                                                    RowLayout {
                                                                        Layout.fillWidth: true
                                                                        MText { text: miniQuota.modelData.label; font.pixelSize: 10; color: root.muted; Layout.fillWidth: true }
                                                                        AnimatedUsageValue { amount: Math.max(0,miniQuota.modelData.value); available: miniQuota.modelData.value >= 0; loading: !root.cacheReady; suffix: "%"; emptyText: "—"; label: miniQuota.modelData.label; fontFamily: root.monoFont; fontPixelSize: 11; textColor: miniQuota.modelData.tint; horizontalAlignment: Text.AlignRight }
                                                                    }
                                                                    Rectangle {
                                                                        Layout.fillWidth: true; implicitHeight: 4; radius: 2; color: root.track
                                                                        Rectangle { width: parent.width * Math.max(0,miniQuota.modelData.value) / 100 * root.pageDataProgress(0); height: parent.height; radius: 2; color: miniQuota.modelData.tint }
                                                                    }
                                                                }
                                                            }
                                                        }
                                                        Repeater {
                                                            model: root.extraWindows(accountRow.modelData)
                                                            delegate: RowLayout {
                                                                required property var modelData
                                                                Layout.fillWidth: true
                                                                Description { text: root.windowLabel(modelData); font.pixelSize: 11 }
                                                                AnimatedUsageValue { amount: root.windowAmount(modelData); available: root.windowHasValue(modelData); loading: !root.cacheReady; money: root.windowIsMoney(modelData); moneyFixed: true; suffix: root.windowIsMoney(modelData) ? " left" : "%"; emptyText: "—"; label: root.windowLabel(modelData); fontFamily: root.monoFont; fontPixelSize: 11; horizontalAlignment: Text.AlignRight }
                                                            }
                                                        }
                                                        AccountUsageReading { account: accountRow.modelData; compact: true }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                            ColumnLayout {
                                id: analyticsContent
                                visible: root.displayedSettingsTab === "Analytics"; Layout.fillWidth: true; spacing: 24
                                opacity: root.pageStage(1)
                                transform: Translate { y: 8 * (1-analyticsContent.opacity) }
                                Flow {
                                    Layout.fillWidth: true; spacing: 6
                                    Repeater { model: [{v:"1",n:"24 hours"},{v:"7",n:"7 days"},{v:"30",n:"30 days"},{v:"90",n:"90 days"}]
                                        delegate: Choice { required property var modelData; keyboardAccessible: true; label: modelData.n; selected: root.analyticsPeriod === modelData.v; onChosen: root.analyticsPeriod = modelData.v }
                                    }
                                }
                                Flow {
                                    Layout.fillWidth: true; spacing: 6
                                    Choice { keyboardAccessible: true; label: "All clients"; selected: root.analyticsClient === "all"; onChosen: root.analyticsClient = "all" }
                                    Repeater {
                                        model: root.analyticsUsageClients
                                        delegate: Choice { required property var modelData; keyboardAccessible: true; label: modelData.provider; selected: root.analyticsClient === modelData.provider; onChosen: root.analyticsClient = modelData.provider }
                                    }
                                }
                                Flow {
                                    visible: root.analyticsClient !== "all" && root.analyticsVendors.length > 1
                                    Layout.fillWidth: true; spacing: 6
                                    Choice { keyboardAccessible: true; label: "All providers"; selected: root.analyticsVendor === "all"; onChosen: root.analyticsVendor = "all" }
                                    Repeater {
                                        model: root.analyticsVendors
                                        delegate: Choice { required property string modelData; keyboardAccessible: true; label: modelData; selected: root.analyticsVendor === modelData; onChosen: root.analyticsVendor = modelData }
                                    }
                                }
                                GridLayout {
                                    opacity: root.pageStage(2)
                                    columns: analyticsContent.width >= 420 ? 3 : 1
                                    Layout.fillWidth: true; columnSpacing: 24; rowSpacing: 16
                                    Repeater {
                                        model: ["tokens","cost","steps"]
                                        delegate: ColumnLayout {
                                            required property string modelData
                                            required property int index
                                            property var amount: modelData === "tokens" ? root.analyticsUsageTotals.totalTokens : modelData === "cost" ? root.analyticsUsageTotals.costUsd : root.analyticsUsageTotals.steps
                                            Layout.fillWidth: true; spacing: 5
                                            Description { text: modelData === "tokens" ? root.analyticsUsageTotals.tokensComplete ? "Tokens" : "Known tokens" : modelData === "cost" ? root.usageCostLabel(root.analyticsUsageTotals) : "Model steps"; font.pixelSize: 12 }
                                            AnimatedUsageValue {
                                                Layout.fillWidth: true
                                                amount: Number(parent.amount || 0); money: modelData === "cost"
                                                costComplete: root.analyticsUsageTotals.costComplete !== false
                                                costEstimated: root.analyticsUsageTotals.costEstimated === true
                                                label: modelData === "tokens" ? "Tokens" : modelData === "cost" ? root.usageCostLabel(root.analyticsUsageTotals) : "Model steps"
                                                loading: !root.usageReady && !root.analyticsError
                                                available: root.usageReady && typeof parent.amount === "number" && (root.analyticsUsageTotals.steps > 0 || root.analyticsUsageTotals.totalTokens > 0)
                                            }
                                        }
                                    }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true; spacing: 10
                                    RowLayout {
                                        Layout.fillWidth: true
                                        SectionTitle { text: root.analyticsClient === "all" ? "Activity" : root.analyticsClient+" activity"; font.pixelSize: 16 }
                                        Choice { keyboardAccessible: true; label: "Line"; selected: prefs.chartMode === "line"; onChosen: { prefs.chartMode = "line"; root.analyticsHoverIndex = -1 } }
                                        Choice { keyboardAccessible: true; label: "Bars"; selected: prefs.chartMode === "bars"; onChosen: { prefs.chartMode = "bars"; root.analyticsHoverIndex = -1 } }
                                    }
                                    Flow {
                                        Layout.fillWidth: true; spacing: 6
                                        Choice { keyboardAccessible: true; label: "Tokens"; selected: root.analyticsMetric === "tokens"; onChosen: root.analyticsMetric = "tokens" }
                                        Choice { keyboardAccessible: true; label: "Cost estimate"; selected: root.analyticsMetric === "cost"; onChosen: root.analyticsMetric = "cost" }
                                    }
                                    Flow {
                                        visible: prefs.chartMode === "bars"
                                        Layout.fillWidth: true; spacing: 6
                                        Choice { keyboardAccessible: true; label: root.analyticsClient === "all" ? "By client" : "By provider"; selected: prefs.analyticsBarsView !== "model"; onChosen: { prefs.analyticsBarsView = "daily"; root.analyticsHoverIndex = -1 } }
                                        Choice { keyboardAccessible: true; label: "By model"; selected: prefs.analyticsBarsView === "model"; onChosen: { prefs.analyticsBarsView = "model"; root.analyticsHoverIndex = -1 } }
                                    }
                                    Item {
                                        id: analyticsGraph
                                        Layout.fillWidth: true; implicitHeight: 238
                                        opacity: root.analyticsMetricSwap
                                        transform: Translate { y: 4 * (1 - root.analyticsMetricSwap) }
                                        property var series: root.analyticsChartSeries
                                        property var targetSeries: []
                                        property var previousSeries: []
                                        function interpolatedSeries() {
                                            let progress = chartMotion.value
                                            return targetSeries.map(item => {
                                                let previous = previousSeries.find(old => old.id === item.id)
                                                let values = ({})
                                                if (previous) for (let point of previous.points) values[point.time] = point.value
                                                let previousOpacity = previous ? Number(previous.opacity === undefined ? 1 : previous.opacity) : 0
                                                let opacity = previousOpacity + ((item.exiting ? 0 : 1)-previousOpacity)*progress
                                                return Object.assign({},item,{opacity:opacity,points:item.points.map(point => ({time:point.time,value:Number(values[point.time] || 0)+(point.value-Number(values[point.time] || 0))*progress}))})
                                            })
                                        }
                                        function transitionSeries() {
                                            if (JSON.stringify(targetSeries.filter(item => !item.exiting)) === JSON.stringify(series)) return
                                            previousSeries = interpolatedSeries().filter(item => item.opacity > 0)
                                            let times = series.length ? series[0].points : previousSeries.length ? previousSeries[0].points : []
                                            let leaving = previousSeries.filter(old => !series.some(item => item.id === old.id)).map(old => Object.assign({},old,{exiting:true,points:times.map(point => ({time:point.time,value:0}))}))
                                            targetSeries = series.concat(leaving)
                                            chartMotion.jump(0)
                                        }
                                        MotionValue { id: chartMotion; targetValue: 1; dataMotion: true; instant: prefs.motionStyle === "reduced" || !root.settingsOpen || root.displayedSettingsTab !== "Analytics" }
                                        MotionValue { id: chartEntrance; targetValue: root.settingsOpen && root.displayedSettingsTab === "Analytics" && root.settingsContentReveal > 0.01 ? 1 : 0; dataMotion: true }
                                        MotionValue { id: chartBars; targetValue: prefs.chartMode === "bars" ? 1 : 0; dataMotion: true; factor: 0.7 }
                                        Component.onCompleted: transitionSeries()
                                        property bool hasActivity: series.some(item => item.points.some(point => point.value > 0)) || (chartMotion.value < 1 && previousSeries.some(item => item.points.some(point => point.value > 0)))
                                        activeFocusOnTab: hasActivity
                                        Accessible.role: Accessible.Chart
                                        Accessible.name: (root.analyticsClient === "all" ? "All clients" : root.analyticsClient) + " " + root.analyticsMetric + " activity. Use left and right arrow keys for recorded values."
                                        Accessible.description: root.analyticsTooltipText(root.analyticsHoverIndex)
                                        Keys.onLeftPressed: root.analyticsHoverIndex = Math.max(0,root.analyticsHoverIndex-1)
                                        Keys.onRightPressed: if (series.length) root.analyticsHoverIndex = Math.min(series[0].points.length-1,root.analyticsHoverIndex+1)
                                        Keys.onEscapePressed: root.analyticsHoverIndex = -1
                                        onActiveFocusChanged: if (!activeFocus) root.analyticsHoverIndex = -1
                                        onSeriesChanged: { root.analyticsHoverIndex = -1; transitionSeries() }
                                        Rectangle { anchors.fill: parent; color: "transparent"; radius: 8; border.width: analyticsGraph.activeFocus ? 2 : 0; border.color: root.primary }
                                        Canvas {
                                            id: analyticsCanvas
                                            anchors.fill: parent
                                            property var series: analyticsGraph.targetSeries
                                            property real progress: chartMotion.value
                                            property real entrance: chartEntrance.value
                                            property real bars: chartBars.value
                                            property color ink: root.foreground
                                            property color labelColor: root.muted
                                            property int hoverIndex: root.analyticsHoverIndex
                                            onSeriesChanged: requestPaint()
                                            onProgressChanged: requestPaint()
                                            onEntranceChanged: requestPaint()
                                            onBarsChanged: requestPaint()
                                            onInkChanged: requestPaint()
                                            onLabelColorChanged: requestPaint()
                                            onHoverIndexChanged: requestPaint()
                                            onWidthChanged: requestPaint()
                                            onHeightChanged: requestPaint()
                                            onPaint: {
                                                let c=getContext("2d"); c.reset()
                                                let left=50, top=12, w=Math.max(1,width-left-10), h=height-42
                                                let count=series.length ? series[0].points.length : 0
                                                if (!count || !analyticsGraph.hasActivity) return
                                                function peak(items, stacked) {
                                                    let highest=0
                                                    let sums=({})
                                                    for (let item of items) for (let point of item.points) {
                                                        sums[point.time]=(sums[point.time] || 0)+point.value
                                                        if (!stacked) highest=Math.max(highest,point.value)
                                                    }
                                                    if (stacked) for (let value of Object.values(sums)) highest=Math.max(highest,value)
                                                    return highest || 1
                                                }
                                                let targetMaximum=peak(series,false)*(1-bars)+peak(series,true)*bars
                                                let previousMaximum=analyticsGraph.previousSeries.length ? peak(analyticsGraph.previousSeries,false)*(1-bars)+peak(analyticsGraph.previousSeries,true)*bars : targetMaximum
                                                let maximum=(previousMaximum+(targetMaximum-previousMaximum)*progress)*1.08
                                                let displayed=analyticsGraph.interpolatedSeries()
                                                let xAt=i => left+w*(i+0.5)/count
                                                let targetHasActivity=analyticsGraph.series.some(item => item.points.some(point => point.value > 0))
                                                c.globalAlpha=entrance*(analyticsGraph.previousSeries.length ? targetHasActivity ? 1 : 1-progress : progress)
                                                c.font="10px sans-serif"; c.fillStyle=labelColor; c.textAlign="left"
                                                for (let i=0;i<=3;i++) {
                                                    let value=maximum*(1-i/3)
                                                    c.fillText(root.analyticsMetric === "cost" ? "$"+value.toFixed(value<1?2:0) : root.countText(Math.round(value)),0,top+h*i/3+4)
                                                }
                                                c.textAlign="center"
                                                let labels=Math.min(4,count)
                                                for (let i=0;i<labels;i++) {
                                                    let index=Math.round(i*(count-1)/Math.max(1,labels-1))
                                                    let date=new Date(series[0].points[index].time*1000)
                                                    c.fillText(root.analyticsPeriod === "1" ? Qt.formatTime(date,"HH:mm") : Qt.formatDate(date,"MMM d"),xAt(index),height-9)
                                                }
                                                c.globalAlpha=1
                                                if (bars > 0) {
                                                    let bar=Math.max(1,Math.min(24,w/count*0.72))
                                                    for (let i=0;i<count;i++) {
                                                        let base=0
                                                        for (let item of displayed) {
                                                            let value=Number(item.points[i].value || 0)*entrance
                                                            c.fillStyle=item.color
                                                            c.globalAlpha=bars*item.opacity*entrance*(hoverIndex < 0 || hoverIndex === i ? 1 : 0.6)
                                                            let bh=h*value/maximum
                                                            c.fillRect(xAt(i)-bar/2,top+h-h*base/maximum-bh,bar,bh)
                                                            base+=value
                                                        }
                                                    }
                                                    c.globalAlpha=1
                                                }
                                                if (bars < 1) {
                                                    c.lineWidth=2.5; c.lineJoin="round"; c.lineCap="round"
                                                    for (let item of displayed) {
                                                        if (!item.points.some(point => point.value > 0)) continue
                                                        c.globalAlpha=(1-bars)*item.opacity*entrance
                                                        let points=item.points.map((point,i) => ({x:xAt(i),y:top+h*(1-point.value*entrance/maximum)}))
                                                        function trace() {
                                                        c.beginPath(); c.moveTo(points[0].x,points[0].y)
                                                        for (let i=1;i<points.length;i++) {
                                                            let a=points[i-1], b=points[i], before=points[Math.max(0,i-2)], after=points[Math.min(points.length-1,i+1)]
                                                            let low=Math.min(a.y,b.y), high=Math.max(a.y,b.y)
                                                            let c1=Math.max(low,Math.min(high,a.y+(b.y-before.y)/6))
                                                            let c2=Math.max(low,Math.min(high,b.y-(after.y-a.y)/6))
                                                            c.bezierCurveTo(a.x+(b.x-a.x)/3,c1,b.x-(b.x-a.x)/3,c2,b.x,b.y)
                                                        }
                                                        }
                                                        trace()
                                                        c.lineTo(points[points.length-1].x,top+h); c.lineTo(points[0].x,top+h); c.closePath()
                                                        let tint=Qt.darker(item.color,1.0)
                                                        let gradient=c.createLinearGradient(0,top,0,top+h)
                                                        gradient.addColorStop(0,Qt.rgba(tint.r,tint.g,tint.b,0.26))
                                                        gradient.addColorStop(1,Qt.rgba(tint.r,tint.g,tint.b,0.015))
                                                        c.fillStyle=gradient; c.fill()
                                                        trace(); c.strokeStyle=item.color; c.stroke()
                                                        if (hoverIndex >= 0 && points[hoverIndex]) {
                                                            c.fillStyle=item.color; c.beginPath(); c.arc(points[hoverIndex].x,points[hoverIndex].y,4,0,Math.PI*2); c.fill()
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                        MText {
                                            anchors.centerIn: parent; width: parent.width-32
                                            opacity: analyticsGraph.hasActivity ? 0 : 1
                                            visible: opacity > 0; color: root.muted
                                            Behavior on opacity { NumberAnimation { duration: root.controlDuration() } }
                                            font.pixelSize: 12; horizontalAlignment: Text.AlignHCenter; wrapMode: Text.WordWrap
                                            text: !root.usageReady ? "Reading local usage…" : root.analyticsError ? root.analyticsError : root.analyticsMetric === "cost" && root.analyticsScopedSamples.length ? root.analyticsChartSeries.length ? "Usage cost is $0.00 for this period." : "No pricing available for these models." : "No recorded activity for this period."
                                        }
                                        MouseArea {
                                            anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.NoButton
                                            onPositionChanged: mouse => {
                                                let count=analyticsGraph.series.length ? analyticsGraph.series[0].points.length : 0
                                                root.analyticsHoverIndex=analyticsGraph.hasActivity && mouse.x >= 50 && mouse.y < height-30 ? Math.max(0,Math.min(count-1,Math.floor((mouse.x-50)/Math.max(1,width-60)*count))) : -1
                                            }
                                            onExited: if (!analyticsGraph.activeFocus) root.analyticsHoverIndex = -1
                                        }
                                        Rectangle {
                                            visible: root.analyticsHoverIndex >= 0 && analyticsGraph.hasActivity
                                            width: Math.min(parent.width-40,Math.max(180,chartHint.implicitWidth+24)); height: chartHint.implicitHeight+20
                                            x: Math.min(parent.width-width,Math.max(0,50+(parent.width-60)*(root.analyticsHoverIndex+0.5)/Math.max(1,analyticsGraph.series.length ? analyticsGraph.series[0].points.length : 1)-width/2))
                                            y: 0; radius: 12; color: root.cardColor
                                            MText { id: chartHint; anchors.fill: parent; anchors.margins: 10; text: root.analyticsTooltipText(root.analyticsHoverIndex); font.pixelSize: 11; wrapMode: Text.WrapAnywhere }
                                        }
                                    }
                                    Flow {
                                        visible: analyticsGraph.series.length > 0
                                        Layout.fillWidth: true; spacing: 12
                                        Repeater {
                                            model: analyticsGraph.series
                                            delegate: RowLayout {
                                                required property var modelData
                                                spacing: 5
                                                Rectangle { width: 7; height: 7; radius: 2; color: modelData.color }
                                                MText { text: modelData.name; font.pixelSize: 10; color: root.muted; elide: Text.ElideMiddle; Layout.maximumWidth: Math.min(260,analyticsContent.width-30) }
                                            }
                                        }
                                    }
                                    Description {
                                        font.pixelSize: 11
                                        text: (root.analyticsMetric === "cost" && root.analyticsUsageTotals.costComplete === false ? "Known costs only. Unpriced models show -." : "Costs include recorded charges and model-price estimates.") + (!root.hiddenProviders.includes("opencode") && (root.analyticsClient === "all" || root.analyticsClient === "OpenCode") && (root.openCodeAnalytics.timeline || {}).partial ? " Some timeline records are unavailable." : "")
                                    }
                                }
                                ColumnLayout {
                                    Layout.fillWidth: true; spacing: 14
                                    SectionTitle { text: "Usage by client"; font.pixelSize: 16 }
                                    Repeater {
                                        model: root.analyticsUsageClients.filter(client => root.analyticsClient === "all" || client.provider === root.analyticsClient).map(client => root.analyticsVendor === "all" ? client : Object.assign({},client,{totals:root.analyticsUsageTotals}))
                                        delegate: ColumnLayout {
                                            required property var modelData
                                            Layout.fillWidth: true; spacing: 5
                                            RowLayout {
                                                Layout.fillWidth: true; spacing: 9
                                                ProviderIcon { name: root.logo(modelData.provider); Layout.preferredWidth: 18; Layout.preferredHeight: 18 }
                                                MText { text: modelData.provider; Layout.fillWidth: true; elide: Text.ElideRight; font.weight: Font.Medium }
                                                AnimatedUsageValue { amount: modelData.totals.totalTokens; available: typeof modelData.totals.totalTokens === "number"; label: modelData.provider+" tokens"; fontPixelSize: 14; Layout.preferredWidth: 80; horizontalAlignment: Text.AlignRight }
                                                AnimatedUsageValue { amount: Number(modelData.totals.costUsd || 0); available: typeof modelData.totals.costUsd === "number"; money: true; costComplete: modelData.totals.costComplete !== false; costEstimated: modelData.totals.costEstimated === true; label: modelData.provider+" cost"; fontPixelSize: 12; textColor: root.muted; Layout.preferredWidth: 100; horizontalAlignment: Text.AlignRight }
                                            }
                                            RowLayout {
                                                Layout.fillWidth: true
                                                MText { text: (root.analyticsUsageTotals.totalTokens ? (100*Number(modelData.totals.totalTokens || 0)/root.analyticsUsageTotals.totalTokens).toFixed(1) : "0")+"% of tokens · "+root.countText(modelData.totals.steps)+" steps"; font.pixelSize: 11; color: root.muted; Layout.fillWidth: true; wrapMode: Text.WordWrap }
                                            }
                                            Rectangle {
                                                Layout.fillWidth: true; implicitHeight: 3; radius: 1.5; color: root.track
                                                Rectangle { width: parent.width * Math.min(1,Number(modelData.totals.totalTokens || 0)/Math.max(1,root.analyticsUsageTotals.totalTokens)); height: parent.height; radius: 1.5; color: root.providerColor(modelData.provider) }
                                            }
                                            Description { visible: modelData.partial || modelData.totals.tokensComplete === false || modelData.totals.costComplete === false; text: [modelData.totals.costComplete === false ? "Known cost only." : "",modelData.totals.tokensComplete === false ? "Output counts are partly unavailable." : "",modelData.partial ? "Some local records could not be read." : ""].filter(note => note.length).join(" "); font.pixelSize: 11 }
                                        }
                                    }
                                    Description { visible: root.usageReady && !root.analyticsUsageClients.length; text: "No local client usage recorded for this period."; font.pixelSize: 12 }
                                    Description { visible: !root.hiddenProviders.includes("opencode") && root.openCodeAnalytics.status === "unavailable"; text: "OpenCode usage is unavailable. Open OpenCode and refresh."; font.pixelSize: 11 }
                                    Description { text: "OpenCode usage is device-wide. Codex follows each visible local account. Recorded and estimated costs are not a bill."; font.pixelSize: 11 }
                                }
                                ColumnLayout {
                                    visible: root.analyticsUsageTotals.totalTokens > 0
                                    Layout.fillWidth: true; spacing: 12
                                    SectionTitle { text: "Tokens by type"; font.pixelSize: 16 }
                                    Row {
                                        Layout.fillWidth: true; height: 7
                                        Repeater {
                                            model: root.analyticsComposition
                                            delegate: Rectangle { required property var modelData; width: parent.width*modelData.value/Math.max(1,root.analyticsUsageTotals.totalTokens); height: 7; color: modelData.color }
                                        }
                                    }
                                    Flow {
                                        Layout.fillWidth: true; spacing: 12
                                        Repeater {
                                            model: root.analyticsComposition
                                            delegate: RowLayout {
                                                required property var modelData
                                                spacing: 5
                                                Rectangle { width: 7; height: 7; radius: 2; color: modelData.color }
                                                MText { text: modelData.name+"  "+root.countText(modelData.value); font.pixelSize: 11; color: root.muted }
                                            }
                                        }
                                    }
                                    Description { visible: root.analyticsUsageTotals.tokensComplete === false; text: "Composition includes known token counts only."; font.pixelSize: 11 }
                                }
                                ColumnLayout {
                                    visible: root.analyticsModels.length > 0
                                    Layout.fillWidth: true; spacing: 14
                                    SectionTitle { text: "Models"; font.pixelSize: 16 }
                                    RowLayout {
                                        Layout.fillWidth: true; spacing: 10
                                        Description { text: "Model"; font.pixelSize: 11 }
                                        MText { text: "Tokens"; color: root.muted; font.pixelSize: 11; Layout.preferredWidth: 74; horizontalAlignment: Text.AlignRight }
                                        MText { text: "Share"; color: root.muted; font.pixelSize: 11; Layout.preferredWidth: 50; horizontalAlignment: Text.AlignRight; visible: analyticsContent.width >= 500 }
                                        MText { text: "Cost"; color: root.muted; font.pixelSize: 11; Layout.preferredWidth: 86; horizontalAlignment: Text.AlignRight }
                                    }
                                    Repeater {
                                        model: root.analyticsModels
                                        delegate: ColumnLayout {
                                            required property var modelData
                                            Layout.fillWidth: true; spacing: 4
                                            RowLayout {
                                                Layout.fillWidth: true; spacing: 10
                                                MText { text: modelData.client === "OpenCode" ? root.openCodeModelName(modelData) : modelData.modelID; Layout.fillWidth: true; elide: Text.ElideMiddle; font.pixelSize: 13; font.weight: Font.Medium }
                                                AnimatedUsageValue { amount: modelData.totalTokens; available: typeof modelData.totalTokens === "number"; label: modelData.modelID+" tokens"; fontPixelSize: 12; Layout.preferredWidth: 74; horizontalAlignment: Text.AlignRight }
                                                MText { text: (100*Number(modelData.totalTokens || 0)/Math.max(1,Number(root.analyticsUsageTotals.totalTokens || 0))).toFixed(1)+"%"; color: root.muted; font.pixelSize: 12; Layout.preferredWidth: 50; horizontalAlignment: Text.AlignRight; visible: analyticsContent.width >= 500 }
                                                AnimatedUsageValue { amount: Number(modelData.costUsd || 0); available: typeof modelData.costUsd === "number"; money: true; costComplete: modelData.costComplete !== false; costEstimated: modelData.costEstimated === true; label: modelData.modelID+" cost"; fontPixelSize: 12; Layout.preferredWidth: 86; horizontalAlignment: Text.AlignRight }
                                            }
                                            Description { text: modelData.client+" · "+modelData.providerID+" · "+root.countText(modelData.steps)+" steps · "+root.countText(modelData.cachedInputTokens)+" cached"; font.pixelSize: 10 }
                                            Rectangle { Layout.fillWidth: true; implicitHeight: 2; color: "transparent"
                                                Rectangle { width: parent.width*Number(modelData.totalTokens || 0)/Math.max(1,Number(root.analyticsUsageTotals.totalTokens || 0)); height: 2; color: root.analyticsModelColor(JSON.stringify([modelData.client,modelData.providerID,modelData.modelID]),modelData.client) }
                                            }
                                            Description { visible: modelData.client === "OpenCode" && !!root.openCodeObservation(modelData).observation && !!root.openCodeObservation(modelData).observation.limitObservedAt; text: root.freeLimitText(root.openCodeObservation(modelData)); font.pixelSize: 11 }
                                        }
                                    }
                                    Description { visible: !root.analyticsModels.length; text: "No model activity recorded in this period."; font.pixelSize: 12 }
                                    Description { visible: !!root.openCodeAnalytics.modelsTruncated; text: "Showing the first 256 models. Totals include all models."; font.pixelSize: 11 }
                                }
                                ColumnLayout {
                                    visible: (root.analyticsClient === "all" || root.analyticsClient === "Codex") && root.analyticsAccounts.length > 0
                                    Layout.fillWidth: true; spacing: 14
                                    SectionTitle { text: "Codex accounts"; font.pixelSize: 16 }
                                    Repeater {
                                        model: root.analyticsAccounts
                                        delegate: ColumnLayout {
                                            required property var modelData
                                            Layout.fillWidth: true; spacing: 4
                                            RowLayout {
                                                Layout.fillWidth: true; spacing: 10
                                                MText { text: modelData.name || modelData.id; Layout.fillWidth: true; elide: Text.ElideMiddle; font.pixelSize: 13 }
                                                AnimatedUsageValue { amount: modelData.input+modelData.output; available: true; label: (modelData.name || modelData.id)+" tokens"; fontPixelSize: 12; horizontalAlignment: Text.AlignRight }
                                            }
                                            Description { text: (modelData.authKind === "api_key" ? "API key · " : "")+root.countText(modelData.requests)+" requests · "+root.countText(modelData.input)+" input · "+root.countText(modelData.output)+" output"; font.pixelSize: 11 }
                                        }
                                    }
                                }
                            }
                            ColumnLayout {
                                visible: root.displayedSettingsTab === "Behaviour"; Layout.fillWidth: true; spacing: 14
                                RowLayout { opacity: root.pageStage(1); transform: ItemGrowth { stage: root.pageStage(1) }
                                    MText { text: "Hover activation"; Layout.fillWidth: true } MSwitch { checked: prefs.hoverEnabled; onToggled: prefs.hoverEnabled = checked } }
                                RowLayout { opacity: root.pageStage(2); transform: ItemGrowth { stage: root.pageStage(2) }
                                    MText { text: "Hide API"; Layout.fillWidth: true } MSwitch { checked: prefs.hideApi; Accessible.name: "Hide API"; onToggled: { prefs.hideApi = checked; prefs.sync() } } }
                                Description { opacity: root.pageStage(3); transform: ItemGrowth { stage: root.pageStage(3) }
                                    text: "In the resource monitor, show OAuth 5-hour and weekly limits only. Overview, Analytics and Providers still show API accounts." }
                                RowLayout { opacity: root.pageStage(4); transform: ItemGrowth { stage: root.pageStage(4) }
                                    MText { text: "Open in fullscreen"; Layout.fillWidth: true } MSwitch { checked: prefs.fullscreenOverride; onToggled: prefs.fullscreenOverride = checked } }
                                Description { opacity: root.pageStage(5); transform: ItemGrowth { stage: root.pageStage(5) }
                                    text: "Off by default. Keep the monitor closed while an app is fullscreen. Enable to allow it over fullscreen apps." }
                                SectionTitle { opacity: root.pageStage(6); transform: ItemGrowth { stage: root.pageStage(6) }
                                    text: "Activation position" }
                                Rectangle { opacity: root.pageStage(6); transform: ItemGrowth { stage: root.pageStage(6) }
                                    
                                    Layout.fillWidth: true; implicitHeight: 144; radius: 20; color: root.cardColor
                                    GridLayout { anchors.fill: parent; anchors.margins: 12; columns: 3; rowSpacing: 6; columnSpacing: 6
                                        Repeater {
                                            model: ["top-left","top-center","top-right","left-center","","right-center","bottom-left","bottom-center","bottom-right"]
                                            delegate: HotspotChoice { required property string modelData; Layout.fillWidth: true; Layout.fillHeight: true; position: modelData }
                                        }
                                    }
                                }
                                Description { opacity: root.pageStage(4); transform: ItemGrowth { stage: root.pageStage(4) }
                                    text: prefs.hotspot.replace("-", " ") }
                                RowLayout { opacity: root.pageStage(7); transform: ItemGrowth { stage: root.pageStage(7) }
                                    MText { text: "Hotspot size · " + prefs.hotspotSize + " px"; Layout.fillWidth: true } MSlider { from: 32; to: 72; stepSize: 4; value: prefs.hotspotSize; onMoved: prefs.hotspotSize = Math.round(value) } }
                                RowLayout { opacity: root.pageStage(8); transform: ItemGrowth { stage: root.pageStage(8) }
                                    MText { text: "Dismiss delay · " + prefs.dismissDelay + " ms"; Layout.fillWidth: true } MSlider { from: 100; to: 1000; stepSize: 50; value: prefs.dismissDelay; onMoved: prefs.dismissDelay = Math.round(value) } }
                                RowLayout { opacity: root.pageStage(9); transform: ItemGrowth { stage: root.pageStage(9) }
                                    MText { text: "Cache refresh · " + prefs.cacheSeconds + " s"; Layout.fillWidth: true } MSlider { from: 2; to: 30; stepSize: 1; value: prefs.cacheSeconds; onMoved: prefs.cacheSeconds = Math.round(value) } }
                                Description { opacity: root.pageStage(10); transform: ItemGrowth { stage: root.pageStage(10) }
                                    text: "The daemon collects quotas every three minutes. This setting only changes how often the drawer reads its cache." }
                                Choice { opacity: root.pageStage(11); transform: ItemGrowth { stage: root.pageStage(11) }
                                    label: "Restore defaults"; onChosen: { prefs.followTheme=true; prefs.colorScheme="mono"; prefs.hoverEnabled=true; prefs.fullscreenOverride=false; prefs.motionMs=240; prefs.dataMotionMs=450; prefs.dismissDelay=350; prefs.layoutWidth=360; prefs.cacheSeconds=5; prefs.viewMode="grid"; prefs.hotspot="top-right"; prefs.staggerEnabled=true; prefs.hiddenProviders="[]"; prefs.hiddenAccounts="[]"; prefs.hideUnavailableAccounts=false; prefs.hideApi=false; prefs.chartMode="line"; prefs.analyticsBarsView="daily"; prefs.hotspotSize=40; prefs.hotspotRevision=1; prefs.fontChoice="auto"; prefs.cardRadius=24; prefs.edgeFades=true; prefs.fadeDepth=28; prefs.localShortcutsEnabled=true; prefs.globalShortcutsEnabled=true; prefs.shortcutBindings="{}"; prefs.bindSyntax="conf"; prefs.motionStyle="smooth"; prefs.trackpadSpeed=1.6; prefs.wispMotion=true } }
                            }
                            ColumnLayout {
                                visible: root.displayedSettingsTab === "Shortcuts"; Layout.fillWidth: true; spacing: 14
                                SectionTitle { opacity: root.pageStage(1); transform: ItemGrowth { stage: root.pageStage(1) }
                                    text: "Desktop shortcuts" }
                                Description { opacity: root.pageStage(2); transform: ItemGrowth { stage: root.pageStage(2) }
                                    text: "Open aether from anywhere in Hyprland. Choose a modifier and key, then copy the generated configuration into your own keybind file. Existing desktop bindings are never changed automatically." }
                                RowLayout { opacity: root.pageStage(3); transform: ItemGrowth { stage: root.pageStage(3) }
                                    
                                    Layout.fillWidth: true
                                    MText { text: "Generate desktop bindings"; Layout.fillWidth: true }
                                    MSwitch { checked: prefs.globalShortcutsEnabled; onToggled: prefs.globalShortcutsEnabled = checked }
                                }
                                Repeater {
                                    model: root.shortcutActions
                                    delegate: Rectangle {
                                        id: actionCard
                                        required property int index
                                        required property var modelData
                                        property var binding: root.bindingFor(modelData)
                                        Layout.fillWidth: true; implicitHeight: bindingContent.implicitHeight + 24
                                        radius: 18; color: root.cardColor
                                        border.width: 1; border.color: root.outline
                                        opacity: (prefs.globalShortcutsEnabled ? 1 : 0.55) * root.pageStage(index+4); transform: ItemGrowth { stage: root.pageStage(index+4) }
                                        ColumnLayout {
                                            id: bindingContent
                                            anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right; anchors.margins: 12
                                            spacing: 8
                                            MText { text: actionCard.modelData.label; font.weight: Font.DemiBold; Layout.fillWidth: true }
                                            Description { text: actionCard.modelData.note; font.pixelSize: 11 }
                                            RowLayout {
                                                Layout.fillWidth: true; spacing: 8
                                                LiquidSelect {
                                                    id: modifierCombo
                                                    prominent: true
                                                    Layout.fillWidth: true
                                                    model: root.shortcutModifiers
                                                    currentIndex: root.shortcutModifiers.indexOf(actionCard.binding.mods)
                                                    enabled: prefs.globalShortcutsEnabled
                                                    font.family: root.sans
                                                    palette.button: root.track; palette.buttonText: root.foreground
                                                    palette.window: root.cardColor; palette.windowText: root.foreground; palette.text: root.foreground; palette.base: root.cardColor
                                                    palette.highlight: root.primary; palette.highlightedText: root.onAccent
                                                    onActivated: function(index) { root.setBinding(actionCard.modelData, "mods", model[index]) }
                                                }
                                                LiquidSelect {
                                                    id: keyCombo
                                                    prominent: true
                                                    Layout.preferredWidth: 104
                                                    model: root.shortcutKeys
                                                    currentIndex: root.shortcutKeys.indexOf(actionCard.binding.key)
                                                    enabled: prefs.globalShortcutsEnabled && actionCard.binding.mods !== "Disabled"
                                                    font.family: root.monoFont
                                                    palette.button: root.track; palette.buttonText: root.foreground
                                                    palette.window: root.cardColor; palette.windowText: root.foreground; palette.text: root.foreground; palette.base: root.cardColor
                                                    palette.highlight: root.primary; palette.highlightedText: root.onAccent
                                                    onActivated: function(index) { root.setBinding(actionCard.modelData, "key", model[index]) }
                                                }
                                            }
                                        }
                                    }
                                }
                                Description { opacity: root.pageStage(7); transform: ItemGrowth { stage: root.pageStage(7) }
                                    visible: prefs.globalShortcutsEnabled && root.duplicateBindings; color: root.danger; text: "Two aether actions use the same shortcut. Choose different combinations before copying." }
                                RowLayout { opacity: root.pageStage(8); transform: ItemGrowth { stage: root.pageStage(8) }
                                    
                                    Layout.fillWidth: true
                                    MText { text: "Hyprland configuration"; Layout.fillWidth: true; font.weight: Font.Medium }
                                    LiquidSelect { Layout.preferredWidth: 160; model: ["Legacy .conf","Lua"]; currentIndex: prefs.bindSyntax === "lua" ? 1 : 0; onActivated: function(index) { prefs.bindSyntax = index === 1 ? "lua" : "conf" }}
                                }
                                TextArea { opacity: root.pageStage(9); transform: ItemGrowth { stage: root.pageStage(9) }
                                    
                                    id: bindingText
                                    Layout.fillWidth: true; Layout.preferredHeight: Math.max(120, Math.min(240, contentHeight + 24))
                                    readOnly: true; selectByMouse: true; wrapMode: TextEdit.WrapAnywhere
                                    focusPolicy: Qt.NoFocus; activeFocusOnPress: false
                                    text: root.hyprlandBindings
                                    color: root.foreground; selectionColor: root.primary; selectedTextColor: root.onAccent
                                    font.family: root.monoFont; font.pixelSize: 11; padding: 12
                                    background: Rectangle { radius: 16; color: root.cardColor; border.width: 1; border.color: root.outline }
                                }
                                RowLayout { opacity: root.pageStage(10); transform: ItemGrowth { stage: root.pageStage(10) }
                                    
                                    Layout.fillWidth: true
                                    Choice { label: "Reset bindings"; onChosen: prefs.shortcutBindings = "{}" }
                                    Item { Layout.fillWidth: true }
                                    Choice {
                                        label: "Copy configuration"
                                        enabled: prefs.globalShortcutsEnabled && !root.duplicateBindings && root.hyprlandBindings.length > 0
                                        opacity: enabled ? 1 : 0.45
                                        onChosen: { bindingText.selectAll(); bindingText.copy() }
                                    }
                                }
                                Description { opacity: root.pageStage(11); transform: ItemGrowth { stage: root.pageStage(11) }
                                    text: "Replace any previously installed aether binds in your Hyprland configuration, check for conflicts with existing desktop shortcuts, then reload Hyprland. Changing or disabling a binding here only updates the generated text; remove the previous compositor binding yourself." }
                                SectionTitle { opacity: root.pageStage(12); transform: ItemGrowth { stage: root.pageStage(12) }
                                    text: "Inside the control centre" }
                                RowLayout { opacity: root.pageStage(13); transform: ItemGrowth { stage: root.pageStage(13) }
                                    
                                    Layout.fillWidth: true
                                    MText { text: "Enable in-app shortcuts"; Layout.fillWidth: true }
                                    MSwitch { checked: prefs.localShortcutsEnabled; onToggled: prefs.localShortcutsEnabled = checked }
                                }
                                Repeater {
                                    model: root.settingsPages.concat(["Refresh local view","Close control centre"])
                                    delegate: Rectangle {
                                        id: localRow
                                        opacity: root.pageStage(index+10); transform: ItemGrowth { stage: root.pageStage(index+10) }
                                        required property string modelData
                                        required property int index
                                        Layout.fillWidth: true; implicitHeight: 42; radius: 12; color: root.cardColor
                                        RowLayout {
                                            anchors.fill: parent; anchors.leftMargin: 12; anchors.rightMargin: 12
                                            MText { text: localRow.modelData; Layout.fillWidth: true }
                                            Rectangle {
                                                implicitWidth: keyLabel.implicitWidth + 16; implicitHeight: 26; radius: 7; color: root.track
                                                MText { id: keyLabel; anchors.centerIn: parent; text: localRow.index < root.settingsPages.length ? "Ctrl+" + (localRow.index + 1) : localRow.index === root.settingsPages.length ? "Ctrl+R" : "Esc"; font.family: root.monoFont; font.pixelSize: 11 }
                                            }
                                        }
                                    }
                                }
                                Description { opacity: root.pageStage(17); transform: ItemGrowth { stage: root.pageStage(17) }
                                    text: "In-app shortcuts work when the control centre has keyboard focus. The hover drawer deliberately does not steal focus." }
                            }
                            ColumnLayout {
                                visible: root.displayedSettingsTab === "Updates"; Layout.fillWidth: true; spacing: 16
                                Description { opacity: root.pageStage(1); transform: ItemGrowth { stage: root.pageStage(1) }
                                    text: "Keep aether up to date from its official GitHub repository. Automatic installation is opt-in. Updates do not modify your project checkout, credentials or preferences." }
                                Rectangle { opacity: root.pageStage(2); transform: ItemGrowth { stage: root.pageStage(2) }
                                    
                                    Layout.fillWidth: true; implicitHeight: updateCard.implicitHeight + 32; radius: 24; color: root.cardColor
                                    ColumnLayout {
                                        id: updateCard; anchors.top: parent.top; anchors.left: parent.left; anchors.right: parent.right; anchors.margins: 16; spacing: 10
                                        SectionTitle { text: "Installed build" }
                                        MText { text: "v" + root.version; font.pixelSize: 34; font.weight: Font.DemiBold }
                                        Description { text: root.updateInfo.installed ? "Commit " + root.updateInfo.installed.slice(0,12) : "Commit receipt unavailable · run full installer" }
                                        Description { text: updateReader.running && root.updateAction !== "status" ? "Checking for updates…" : root.updateInfo.message || "No update check yet" }
                                        Description { visible: !!root.updateInfo.candidate; text: "Candidate " + String(root.updateInfo.candidate || "").slice(0,12) }
                                        Description { visible: !!root.updateInfo.checked; text: "Last checked " + (root.updateInfo.checked || "") }
                                    }
                                }
                                RowLayout { opacity: root.pageStage(3); transform: ItemGrowth { stage: root.pageStage(3) }
                                    
                                    Layout.fillWidth: true
                                    MText { text: "Automatically install updates"; Layout.fillWidth: true }
                                    MSwitch { checked: prefs.autoUpdate; onToggled: { prefs.autoUpdate = checked; prefs.sync() } }
                                }
                                SectionTitle { opacity: root.pageStage(4); transform: ItemGrowth { stage: root.pageStage(4) }
                                    text: "Update channel" }
                                RowLayout { opacity: root.pageStage(5); transform: ItemGrowth { stage: root.pageStage(5) }
                                    
                                    Layout.fillWidth: true
                                    LiquidSelect { Layout.fillWidth: true; model: ["Stable releases","Development"]; currentIndex: prefs.updateChannel === "development" ? 1 : 0; onActivated: function(index) { prefs.updateChannel = index === 1 ? "development" : "stable"; prefs.sync(); root.runUpdater("status") } }
                                }
                                Description { opacity: root.pageStage(6); transform: ItemGrowth { stage: root.pageStage(6) }
                                    text: prefs.updateChannel === "stable" ? "Only published, non-prerelease GitHub releases. Until a release is published, there is no stable update." : "Tracks main commits. Development builds may introduce regressions; choose Stable if you prefer fewer changes." }
                                RowLayout { opacity: root.pageStage(7); transform: ItemGrowth { stage: root.pageStage(7) }
                                    
                                    Layout.fillWidth: true
                                    Choice { label: "Check for updates"; enabled: !updateReader.running && !root.updateInfo.busy; onChosen: root.runUpdater("check") }
                                    Choice { label: "Install update"; enabled: !updateReader.running && !root.updateInfo.busy; onChosen: root.runUpdater("apply") }
                                    Choice { label: "Roll back"; enabled: !updateReader.running && !root.updateInfo.busy && !!root.updateInfo.rollbackAvailable; onChosen: root.runUpdater("rollback") }
                                }
                                Description { opacity: root.pageStage(8); transform: ItemGrowth { stage: root.pageStage(8) }
                                    text: "The systemd user timer checks every six hours when automatic installation is enabled. The updater builds before replacing files, refuses downgrades or divergent commits, and restores previous files on installation errors. A previous build is retained for manual rollback. No sudo. If Quickshell does not reload automatically, restart only aether." }
                                LinkRow { opacity: root.pageStage(9); transform: ItemGrowth { stage: root.pageStage(9) }
                                    label: "Release history ↗"; url: "https://github.com/maynkudu/aether-ai/releases" }
                                LinkRow { opacity: root.pageStage(10); transform: ItemGrowth { stage: root.pageStage(10) }
                                    label: "Development commits ↗"; url: "https://github.com/maynkudu/aether-ai/commits/main" }
                            }
                            ColumnLayout {
                                visible: root.displayedSettingsTab === "About"; Layout.fillWidth: true; spacing: 16
                                Rectangle { opacity: root.pageStage(1); transform: ItemGrowth { stage: root.pageStage(1) }
                                    
                                    Layout.fillWidth: true; implicitHeight: 222; radius: 26; color: root.cardColor
                                    ColumnLayout { anchors.fill: parent; anchors.margins: 24; spacing: 8
                                        RowLayout { Layout.fillWidth: true
                                            Description { text: "INDEPENDENT SOFTWARE"; font.pixelSize: 11; font.letterSpacing: 1.3 }
                                            Choice { label: "MIT"; onChosen: Qt.openUrlExternally("https://github.com/maynkudu/aether-ai/blob/main/LICENSE") }
                                        }
                                        RowLayout {
                                            Layout.fillWidth: true; spacing: 12
                                            WispMark { Layout.preferredWidth: 46; Layout.preferredHeight: 46 }
                                            MText { text: "aether.ai"; font.pixelSize: 48; font.weight: Font.DemiBold; font.letterSpacing: -2.2; Layout.fillWidth: true; elide: Text.ElideRight }
                                        }
                                        Description { text: "Intelligence, within limits." }
                                        Description { text: "Meet Wisp, our little quota companion."; font.pixelSize: 12 }
                                        Item { Layout.fillHeight: true }
                                        RowLayout { Layout.fillWidth: true
                                            MText { text: "v" + root.version; font.family: root.monoFont; color: root.primary }
                                            Item { Layout.fillWidth: true }
                                            Description { text: "Rust × Quickshell"; Layout.fillWidth: false }
                                        }
                                    }
                                }
                                SectionTitle { opacity: root.pageStage(2); transform: ItemGrowth { stage: root.pageStage(2) }
                                    text: "Made by" }
                                LinkRow { opacity: root.pageStage(3); transform: ItemGrowth { stage: root.pageStage(3) }
                                    label: "maynkudu · Creator"; url: "https://github.com/maynkudu" }
                                LinkRow { opacity: root.pageStage(4); transform: ItemGrowth { stage: root.pageStage(4) }
                                    label: "Project contributors"; url: "https://github.com/maynkudu/aether-ai/graphs/contributors" }
                                SectionTitle { opacity: root.pageStage(5); transform: ItemGrowth { stage: root.pageStage(5) }
                                    text: "Open-source community" }
                                LinkRow { opacity: root.pageStage(6); transform: ItemGrowth { stage: root.pageStage(6) }
                                    label: "GitHub repository"; githubIcon: true; url: "https://github.com/maynkudu/aether-ai" }
                                LinkRow { opacity: root.pageStage(7); transform: ItemGrowth { stage: root.pageStage(7) }
                                    label: "Issues & feature requests"; url: "https://github.com/maynkudu/aether-ai/issues" }
                                LinkRow { opacity: root.pageStage(8); transform: ItemGrowth { stage: root.pageStage(8) }
                                    label: "Changelog"; url: "https://github.com/maynkudu/aether-ai/blob/main/CHANGELOG.md" }
                                LinkRow { opacity: root.pageStage(9); transform: ItemGrowth { stage: root.pageStage(9) }
                                    label: "MIT license"; url: "https://github.com/maynkudu/aether-ai/blob/main/LICENSE" }
                                LinkRow { opacity: root.pageStage(10); transform: ItemGrowth { stage: root.pageStage(10) }
                                    label: "Brand artwork sources"; url: "https://github.com/maynkudu/aether-ai/blob/main/shell/BRAND-ASSETS.md" }
                                Description { opacity: root.pageStage(11); transform: ItemGrowth { stage: root.pageStage(11) }
                                    text: "Local-first. No telemetry. No inference proxy. No changes to T3 Code or Caelestia." }
                            }
                        }
                        }
                        ScrollFade { anchors.fill: pageScroll; viewport: pageScroll }
                    }
                }
            }
        }
    }
}
