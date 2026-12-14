import { pathToFileURL } from 'node:url';

const DEFAULT_VARIANTS = 3;

function hourBucketForDate(now) {
  return [
    now.getUTCFullYear().toString().padStart(4, '0'),
    (now.getUTCMonth() + 1).toString().padStart(2, '0'),
    now.getUTCDate().toString().padStart(2, '0'),
    now.getUTCHours().toString().padStart(2, '0'),
  ].join('');
}

function stableHash(input) {
  let hash = 5381;
  for (let i = 0; i < input.length; i += 1) {
    hash = ((hash << 5) + hash) ^ input.charCodeAt(i);
    hash &= 0x7fffffff;
  }
  return hash;
}

function versionCodeForUtcHour(now) {
  const bucket = hourBucketForDate(now);
  const numeric = Number.parseInt(bucket, 10);
  if (!Number.isFinite(numeric)) {
    return 1;
  }
  // Unique per UTC hour within Android versionCode int32 (through ~2046).
  return (numeric % 2_000_000_000) + 10_000;
}

/**
 * Picks one of `variants` demo builds per UTC hour. versionName bumps patch;
 * versionCode is derived from the UTC hour bucket so distinct hourly CI runs
 * do not share the same Faro bundle id when the name variant repeats.
 */
export function resolveDemoAppVersionSelection(
  baseVersion,
  { now = new Date(), variants = DEFAULT_VARIANTS } = {},
) {
  const match = /^(\d+)\.(\d+)\.(\d+)$/.exec(baseVersion);
  if (!match || !Number.isFinite(variants) || variants < 1) {
    return { versionName: baseVersion, versionCode: versionCodeForUtcHour(now) };
  }

  const [major, minor, patch] = match.slice(1).map(Number);
  const variant = stableHash(`${baseVersion}|${hourBucketForDate(now)}`) % variants;
  return {
    versionName: `${major}.${minor}.${patch + variant}`,
    versionCode: versionCodeForUtcHour(now),
  };
}

export function resolveDemoAppVersion(baseVersion, options) {
  return resolveDemoAppVersionSelection(baseVersion, options).versionName;
}

export function resolveDemoAppVersionCode(baseVersion, options) {
  return resolveDemoAppVersionSelection(baseVersion, options).versionCode;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const baseVersion = process.argv[2] ?? '1.0.0';
  const variants = Number.parseInt(process.env.DEMO_APP_VERSION_VARIANTS ?? `${DEFAULT_VARIANTS}`, 10);
  const selection = resolveDemoAppVersionSelection(baseVersion, { variants });

  if (process.argv.includes('--version-code')) {
    console.log(selection.versionCode);
  } else {
    console.log(selection.versionName);
  }
}