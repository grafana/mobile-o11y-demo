import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import {
  resolveDemoAppVersion,
  resolveDemoAppVersionCode,
  resolveDemoAppVersionSelection,
} from './resolve-demo-app-version.mjs';

describe('resolveDemoAppVersion', () => {
  const hour = new Date(Date.UTC(2026, 5, 17, 12, 34));

  it('keeps the same version variant within a UTC hour', () => {
    const first = resolveDemoAppVersion('1.0.0', { now: hour });
    const second = resolveDemoAppVersion('1.0.0', {
      now: new Date(Date.UTC(2026, 5, 17, 12, 59)),
    });

    assert.equal(first, second);
  });

  it('keeps generated patch versions within the configured variant range', () => {
    const version = resolveDemoAppVersion('1.0.4', { now: hour, variants: 3 });

    assert.match(version, /^1\.0\.[4-6]$/);
  });

  it('falls back to the base version for invalid input', () => {
    assert.equal(resolveDemoAppVersion('1.0', { now: hour }), '1.0');
    assert.equal(resolveDemoAppVersion('1.0.0', { now: hour, variants: 0 }), '1.0.0');
    assert.equal(resolveDemoAppVersion('1.0.0', { now: hour, variants: Number.NaN }), '1.0.0');
  });

  it('uses a UTC-hour versionCode independent of the name variant', () => {
    const hour18 = new Date(Date.UTC(2025, 11, 14, 18, 0, 0));
    const hour20 = new Date(Date.UTC(2025, 11, 14, 20, 0, 0));
    const at18 = resolveDemoAppVersionSelection('1.0.0', { now: hour18, variants: 3 });
    const at20 = resolveDemoAppVersionSelection('1.0.0', { now: hour20, variants: 3 });

    assert.match(at18.versionName, /^1\.0\.[0-2]$/);
    assert.match(at20.versionName, /^1\.0\.[0-2]$/);
    assert.notEqual(at18.versionCode, at20.versionCode);
    assert.equal(
      resolveDemoAppVersionCode('1.0.0', { now: hour18, variants: 3 }),
      at18.versionCode,
    );
  });
});
