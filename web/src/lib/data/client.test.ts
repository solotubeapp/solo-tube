import { loadDict, loadExplains, loadSearchIndex, resetDataCacheForTests } from './client';

afterEach(() => {
  resetDataCacheForTests();
  vi.unstubAllGlobals();
});

describe('data loaders', () => {
  it('fetches each file once, and tries again after a failure', async () => {
    let ok = false;
    const fetchMock = vi.fn(async () => ({ ok, status: ok ? 200 : 503, json: async () => ({ entries: { a: { lemma: 'a' } }, items: [], videos: [] }) }));
    vi.stubGlobal('fetch', fetchMock);
    // A dictionary that can't load is empty; the next call tries again.
    expect(Object.keys((await loadDict('v1')).entries)).toEqual([]);
    await expect(loadExplains('v1')).rejects.toThrow('503');
    await expect(loadSearchIndex()).rejects.toThrow('503');
    ok = true;
    expect(Object.keys((await loadDict('v1')).entries)).toEqual(['a']);
    await loadDict('v1');
    expect((await loadExplains('v1')).size).toBe(0);
    expect(await loadSearchIndex()).toEqual({ videos: [], forms: {} });
    expect(fetchMock).toHaveBeenCalledTimes(6);
  });
});
