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

/**
 * Picks one of `variants` demo builds per UTC hour. versionName bumps patch;
 * versionCode is variant + 1 so APK and Faro bundle ids stay aligned.
 */
export function resolveDemoAppVersionSelection(
  baseVersion,
  { now = new Date(), variants = DEFAULT_VARIANTS } = {},
) {
  const match = /^(\d+)\.(\d+)\.(\d+)$/.exec(baseVersion);
  if (!match || !Number.isFinite(variants) || variants < 1) {
    return { versionName: baseVersion, versionCode: 1 };
  }

  const [major, minor, patch] = match.slice(1).map(Number);
  const variant = stableHash(`${baseVersion}|${hourBucketForDate(now)}`) % variants;
  return {
    versionName: `${major}.${minor}.${patch + variant}`,
    versionCode: variant + 1,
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