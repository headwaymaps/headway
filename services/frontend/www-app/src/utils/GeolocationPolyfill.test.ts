import { afterEach, describe, expect, test, vi } from 'vitest';
import GeolocationPolyfill from './GeolocationPolyfill';

vi.mock('quasar', () => ({ Platform: { is: {} } }));

function positionAged(ms: number): GeolocationPosition {
  return { timestamp: Date.now() - ms } as GeolocationPosition;
}

describe('currentPosition', () => {
  test('is unknown until the browser reports one', () => {
    expect(new GeolocationPolyfill().currentPosition()).toBeUndefined();
  });

  test('is a recent position', () => {
    const geolocation = new GeolocationPolyfill();
    geolocation.mostRecentPosition = positionAged(1_000);
    expect(geolocation.currentPosition()).toBe(geolocation.mostRecentPosition);
  });

  test('is an old position only while still watching', () => {
    const geolocation = new GeolocationPolyfill();
    geolocation.mostRecentPosition = positionAged(600_000);
    expect(geolocation.currentPosition()).toBeUndefined();
    geolocation.isWatching = true;
    expect(geolocation.currentPosition()).toBe(geolocation.mostRecentPosition);
  });
});

describe('positionIfPermitted', () => {
  afterEach(() => vi.unstubAllGlobals());

  function stubBrowser(state: PermissionState) {
    const getCurrentPosition = vi.fn((success: PositionCallback) =>
      success(positionAged(0)),
    );
    vi.stubGlobal('navigator', {
      permissions: { query: () => Promise.resolve({ state }) },
      geolocation: { getCurrentPosition },
    });
    return getCurrentPosition;
  }

  test('asks the browser when the user has already allowed it', async () => {
    stubBrowser('granted');
    const geolocation = new GeolocationPolyfill();
    geolocation.isRegistered = true;
    expect(await geolocation.positionIfPermitted()).toBeDefined();
  });

  test('never prompts the user', async () => {
    const getCurrentPosition = stubBrowser('prompt');
    const geolocation = new GeolocationPolyfill();
    expect(await geolocation.positionIfPermitted()).toBeUndefined();
    expect(getCurrentPosition).not.toHaveBeenCalled();
  });
});
