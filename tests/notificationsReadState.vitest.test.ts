/**
 * Alerts bell read/dismiss state — merge on mark-all, per-row dismiss wiring.
 */
import { describe, it, expect } from 'vitest';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';

const root = process.cwd();

function read(rel: string): string {
  return readFileSync(join(root, rel), 'utf8');
}

describe('notifications read state', () => {
  it('markAllAsRead merges into existing readIds instead of replacing', () => {
    const src = read('context/NotificationsContext.tsx');
    expect(src).toMatch(/setReadIds\(\(prev\) => new Set\(\[\.\.\.prev, \.\.\.notifications\.map/);
    expect(src).not.toMatch(/setReadIds\(\(\) => new Set\(notifications\.map/);
  });

  it('mark-all persists source acknowledgments only through the server', () => {
    const src = read('context/NotificationsContext.tsx');
    expect(src).not.toContain('dismissGraceUntilRef');
    expect(src).toContain('ack_my_finova_threshold_alerts');
    expect(src).toContain('acknowledgeSourceThreshold(notifications.map(n=>n.id))');
    expect(src).toContain('filter(id=>!isSourceThresholdAlert(id))');
  });

  it('header popover supports per-row dismiss without navigation', () => {
    const src = read('components/HeaderAlertsPopover.tsx');
    expect(src).toContain('markAsRead(n.id)');
    expect(src).toContain('Mark as read');
    expect(src).toContain('onOpenNotification(n)');
  });
});
