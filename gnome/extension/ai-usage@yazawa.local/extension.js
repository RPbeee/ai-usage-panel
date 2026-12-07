// AI Usage (Claude / Codex / Gemini) — GNOME Shell extension (GNOME 45+)
//
// Top bar shows each service's most urgent remaining quota
// (5-hour window if there is one, otherwise weekly):
//     C 63% · X 78% · G 88%
// Clicking opens a dropdown with card-style progress gauges per service,
// reset countdowns, the Antigravity Claude/GPT group, and a refresh button.
//
// Numbers come from ai_usage.py bundled in this folder. The extension runs
// it every 5 minutes (and on demand) and reads
// ~/.cache/ai-usage-panel/usage.json every 30 seconds.

import GObject from 'gi://GObject';
import GLib from 'gi://GLib';
import Gio from 'gi://Gio';
import St from 'gi://St';
import Clutter from 'gi://Clutter';

import {Extension} from 'resource:///org/gnome/shell/extensions/extension.js';
import * as Main from 'resource:///org/gnome/shell/ui/main.js';
import * as PanelMenu from 'resource:///org/gnome/shell/ui/panelMenu.js';
import * as PopupMenu from 'resource:///org/gnome/shell/ui/popupMenu.js';

const COLLECT_INTERVAL_S = 300;   // re-run ai_usage.py
const READ_INTERVAL_S = 30;       // re-read the cache file
const BAR_WIDTH = 276;

function levelKey(pct) {
    if (pct === null || pct === undefined || isNaN(pct))
        return 'unknown';
    if (pct <= 20)
        return 'low';
    if (pct <= 50)
        return 'warn';
    return 'ok';
}

function levelClass(pct) {
    return `ai-usage-${levelKey(pct)}`;
}

function fillClass(pct) {
    return `ai-usage-fill-${levelKey(pct)}`;
}

function mainWindow(provider) {
    const wins = provider.windows || [];
    return wins.find(w => w.kind === '5h') || wins.find(w => w.kind === 'weekly') || null;
}

function sortWindows(wins) {
    const rank = w => {
        if (w.kind === '5h')
            return w.extra_label ? 1 : 0;
        if (w.kind === 'weekly')
            return w.extra_label ? 3 : 2;
        return 4;
    };
    return [...(wins || [])].sort((a, b) => rank(a) - rank(b));
}

function formatUpdatedLocal(isoStr) {
    if (!isoStr)
        return '';
    const d = new Date(isoStr);
    if (isNaN(d.getTime()))
        return isoStr.replace('T', ' ').slice(0, 19);
    const pad = n => String(n).padStart(2, '0');
    return `${pad(d.getMonth() + 1)}/${pad(d.getDate())} ${pad(d.getHours())}:${pad(d.getMinutes())}`;
}

function buildGaugeRow(w) {
    const row = new St.BoxLayout({
        orientation: Clutter.Orientation.VERTICAL,
        style_class: 'ai-usage-row',
    });

    const pct = w.remaining_pct;
    const valid = pct !== null && pct !== undefined && !isNaN(pct);
    const clamped = valid ? Math.max(0, Math.min(100, pct)) : null;

    // Top row: window label (left) + remaining % (right)
    const meta = new St.BoxLayout({
        style_class: 'ai-usage-row-meta',
        x_expand: true,
    });
    const titleText = w.extra_label ? `${w.label}（${w.extra_label}）` : w.label;
    meta.add_child(new St.Label({
        text: titleText,
        style_class: 'ai-usage-win-label',
        x_expand: true,
        y_align: Clutter.ActorAlign.CENTER,
    }));
    meta.add_child(new St.Label({
        text: valid ? `残り ${Math.round(clamped)}%` : '--%',
        style_class: `ai-usage-win-pct ${levelClass(clamped)}`,
        y_align: Clutter.ActorAlign.CENTER,
    }));
    row.add_child(meta);

    // Progress bar track + fill
    const track = new St.Bin({
        style_class: 'ai-usage-bar-track',
        x_align: Clutter.ActorAlign.START,
        y_align: Clutter.ActorAlign.CENTER,
    });
    track.set_width(BAR_WIDTH);

    if (valid && clamped > 0) {
        const rawPx = Math.round(clamped / 100 * BAR_WIDTH);
        const fillPx = Math.max(6, Math.min(BAR_WIDTH, rawPx));
        const fill = new St.Widget({
            style_class: `ai-usage-bar-fill ${fillClass(clamped)}`,
            y_expand: true,
        });
        fill.set_width(fillPx);
        track.set_child(fill);
    }
    row.add_child(track);

    // Reset countdown (if available)
    if (w.reset_text) {
        row.add_child(new St.Label({
            text: w.reset_text,
            style_class: 'ai-usage-reset-text',
            x_align: Clutter.ActorAlign.END,
        }));
    }

    return row;
}

// "残りリセット回数  N回" row (rate-limit reset credits; Codex only for now)
function buildResetCreditsRow(rc) {
    const row = new St.BoxLayout({
        style_class: 'ai-usage-row-meta ai-usage-reset-credits',
        x_expand: true,
    });
    row.add_child(new St.Label({
        text: rc.stale ? '残りリセット回数（古い値）' : '残りリセット回数',
        style_class: 'ai-usage-win-label',
        x_expand: true,
        y_align: Clutter.ActorAlign.CENTER,
    }));
    let text = `${rc.available}回`;
    if (rc.applicable !== null && rc.applicable !== undefined && rc.applicable !== rc.available)
        text += `（今使えるのは${rc.applicable}回）`;
    row.add_child(new St.Label({
        text,
        style_class: `ai-usage-win-pct ${rc.available > 0 ? 'ai-usage-ok' : 'ai-usage-unknown'}`,
        y_align: Clutter.ActorAlign.CENTER,
    }));
    return row;
}

function buildProviderCard(p) {
    const card = new St.BoxLayout({
        orientation: Clutter.Orientation.VERTICAL,
        style_class: 'ai-usage-card',
    });

    // Header: badge + provider name + optional stale tag
    const header = new St.BoxLayout({
        style_class: 'ai-usage-card-header',
        x_expand: true,
    });
    const mw = mainWindow(p);
    const mPct = mw ? mw.remaining_pct : null;
    header.add_child(new St.Label({
        text: p.short || '?',
        style_class: `ai-usage-badge ${fillClass(mPct)}`,
        y_align: Clutter.ActorAlign.CENTER,
    }));
    header.add_child(new St.Label({
        text: p.label,
        style_class: 'ai-usage-provider-title',
        x_expand: true,
        y_align: Clutter.ActorAlign.CENTER,
    }));
    if (p.stale) {
        header.add_child(new St.Label({
            text: '古い値',
            style_class: 'ai-usage-stale-badge',
            y_align: Clutter.ActorAlign.CENTER,
        }));
    }
    card.add_child(header);

    const wins = sortWindows(p.windows);
    for (const w of wins)
        card.add_child(buildGaugeRow(w));

    const rc = p.reset_credits;
    if (rc && typeof rc.available === 'number')
        card.add_child(buildResetCreditsRow(rc));

    for (const g of p.extra_groups || []) {
        const gWins = sortWindows(g.windows);
        if (gWins.length === 0)
            continue;
        card.add_child(new St.Label({
            text: g.label,
            style_class: 'ai-usage-group-title',
        }));
        for (const w of gWins)
            card.add_child(buildGaugeRow(w));
    }

    if (wins.length === 0 && (p.extra_groups || []).length === 0) {
        const errLabel = new St.Label({
            text: `⚠ ${(p.error || 'データなし').slice(0, 120)}`,
            style_class: 'ai-usage-error-text',
        });
        errLabel.clutter_text.line_wrap = true;
        card.add_child(errLabel);
    }

    return card;
}

const Indicator = GObject.registerClass(
class Indicator extends PanelMenu.Button {
    _init(extPath) {
        super._init(0.0, 'AI Usage', false);
        this._extPath = extPath;
        this._cacheFile = GLib.build_filenamev(
            [GLib.get_user_cache_dir(), 'ai-usage-panel', 'usage.json']);
        this._collecting = false;

        // --- panel face: one label per provider, coloured by its own level
        const box = new St.BoxLayout({style_class: 'panel-status-menu-box'});
        this._faceLabels = {};
        const order = [['claude', 'C'], ['codex', 'X'], ['antigravity', 'G']];
        order.forEach(([id, short], i) => {
            if (i > 0)
                box.add_child(new St.Label({text: '·', style_class: 'ai-usage-sep'}));
            const label = new St.Label({
                text: `${short} --%`,
                style_class: 'ai-usage-label ai-usage-unknown',
                y_align: Clutter.ActorAlign.CENTER,
            });
            this._faceLabels[id] = {label, short};
            box.add_child(label);
        });
        this.add_child(box);

        // --- dropdown body: custom container inside non-reactive menu item
        this._bodyItem = new PopupMenu.PopupBaseMenuItem({
            reactive: false,
            can_focus: false,
            style_class: 'ai-usage-menu-item',
        });
        this._bodyBox = new St.BoxLayout({
            orientation: Clutter.Orientation.VERTICAL,
            style_class: 'ai-usage-popup',
        });
        this._ifaceSettings = new Gio.Settings({schema_id: 'org.gnome.desktop.interface'});
        this._syncColorScheme();
        this._colorSchemeId = this._ifaceSettings.connect(
            'changed::color-scheme', () => this._syncColorScheme());
        this._bodyItem.add_child(this._bodyBox);
        this.menu.addMenuItem(this._bodyItem);

        this._separator = new PopupMenu.PopupSeparatorMenuItem();
        this.menu.addMenuItem(this._separator);
        this._refreshItem = new PopupMenu.PopupMenuItem('今すぐ更新');
        this._refreshItem.connect('activate', () => this._runCollector());
        this.menu.addMenuItem(this._refreshItem);

        this._refreshData();
        this._runCollector();
        this._readTimer = GLib.timeout_add_seconds(
            GLib.PRIORITY_DEFAULT, READ_INTERVAL_S, () => {
                this._refreshData();
                return GLib.SOURCE_CONTINUE;
            });
        this._collectTimer = GLib.timeout_add_seconds(
            GLib.PRIORITY_DEFAULT, COLLECT_INTERVAL_S, () => {
                this._runCollector();
                return GLib.SOURCE_CONTINUE;
            });
    }

    _runCollector() {
        if (this._collecting)
            return;
        this._collecting = true;
        this._refreshItem.label.text = '更新中…';
        try {
            const script = GLib.build_filenamev([this._extPath, 'ai_usage.py']);
            const proc = Gio.Subprocess.new(
                ['python3', script, '--write-cache'],
                Gio.SubprocessFlags.STDOUT_SILENCE | Gio.SubprocessFlags.STDERR_SILENCE);
            proc.wait_async(null, (p, res) => {
                try {
                    p.wait_finish(res);
                } catch (e) {
                    logError(e, 'AI Usage: collector failed');
                }
                this._collecting = false;
                if (this._refreshItem)
                    this._refreshItem.label.text = '今すぐ更新';
                this._refreshData();
            });
        } catch (e) {
            logError(e, 'AI Usage: could not start collector');
            this._collecting = false;
            if (this._refreshItem)
                this._refreshItem.label.text = '今すぐ更新';
        }
    }

    _readCache() {
        try {
            const file = Gio.File.new_for_path(this._cacheFile);
            const [ok, bytes] = file.load_contents(null);
            if (!ok)
                return null;
            return JSON.parse(new TextDecoder().decode(bytes));
        } catch (e) {
            return null;
        }
    }

    _refreshData() {
        const doc = this._readCache();
        this._bodyBox.destroy_all_children();

        if (!doc || !Array.isArray(doc.providers)) {
            this._bodyBox.add_child(new St.Label({
                text: 'データなし（収集中…）',
                style_class: 'ai-usage-empty',
            }));
            return;
        }

        for (const p of doc.providers) {
            const face = this._faceLabels[p.id];
            if (!face)
                continue;
            const w = mainWindow(p);
            const pct = w ? w.remaining_pct : null;
            face.label.text = `${face.short} ${pct === null || pct === undefined ? '--' : Math.round(pct) + '%'}${p.stale ? '!' : ''}`;
            face.label.style_class = `ai-usage-label ${levelClass(pct)}`;
        }

        for (const p of doc.providers)
            this._bodyBox.add_child(buildProviderCard(p));

        const updated = formatUpdatedLocal(doc.updated_at);
        if (updated) {
            this._bodyBox.add_child(new St.Label({
                text: `最終更新 ${updated}`,
                style_class: 'ai-usage-updated',
                x_align: Clutter.ActorAlign.END,
            }));
        }
    }

    _syncColorScheme() {
        const scheme = this._ifaceSettings?.get_string('color-scheme') || 'default';
        if (scheme === 'prefer-dark')
            this._bodyBox.add_style_class_name('ai-usage-dark');
        else
            this._bodyBox.remove_style_class_name('ai-usage-dark');
    }

    destroy() {
        if (this._colorSchemeId && this._ifaceSettings) {
            this._ifaceSettings.disconnect(this._colorSchemeId);
            this._colorSchemeId = null;
        }
        this._ifaceSettings = null;
        if (this._readTimer) {
            GLib.source_remove(this._readTimer);
            this._readTimer = null;
        }
        if (this._collectTimer) {
            GLib.source_remove(this._collectTimer);
            this._collectTimer = null;
        }
        super.destroy();
    }
});

export default class AiUsageExtension extends Extension {
    enable() {
        this._indicator = new Indicator(this.path);
        Main.panel.addToStatusArea(this.uuid, this._indicator);
    }

    disable() {
        this._indicator?.destroy();
        this._indicator = null;
    }
}
