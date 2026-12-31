      (error) => error.code === "unauthenticated",
    );
  }
});

test("public Kirari reads are explicitly allowlisted for guests", () => {
  assert.deepEqual([...require("../src/kirariDomain").KIRARI_PUBLIC_READS].sort(), [
    "getAudioLibrary", "getComments", "getCreatorReels", "getFeed",
    "getHashtagFeed", "getReel", "getReelsByAudio",
  ]);
});

test("editor settings are bounded and unsafe filter values fall back to original", () => {
  assert.deepEqual(normalizeEditSettings({
    trimStartSeconds: -10,
    trimEndSeconds: 999,
    speed: 9,
    filter: "arbitrary",
    overlayText: "x".repeat(100),
    coverTimeSeconds: -5,
  }), {
    trimStartSeconds: 0,
    trimEndSeconds: 60,
    speed: 2,
    filter: "none",
    overlayText: "x".repeat(80),
    coverTimeSeconds: 0,
    originalAudioVolume: 1,
    addedAudioVolume: 0.85,
    cropX: 0.5,
    cropY: 0.5,
    overlayStartSeconds: 0,
    overlayEndSeconds: 60,
  });
  const bounded = normalizeEditSettings({
    trimStartSeconds: 55, trimEndSeconds: 2, coverTimeSeconds: 0,
    originalAudioVolume: 4, addedAudioVolume: -2,
    overlayStartSeconds: 90, overlayEndSeconds: 1,
  });
  assert.equal(bounded.trimEndSeconds, 58);
  assert.equal(bounded.coverTimeSeconds, 55);
  assert.equal(bounded.originalAudioVolume, 1);
  assert.equal(bounded.addedAudioVolume, 0);
  assert.equal(bounded.overlayStartSeconds, 58);
  assert.equal(bounded.overlayEndSeconds, 58);
});

test("Kirari metadata accepts bounded catalog IDs and rejects malformed IDs and categories", () => {
  assert.deepEqual(require("../src/kirariDomain").normalizeEntityIds(
    ["jikan:1", "anilist:22", "jikan:1"], "animeIds", 5,
  ), ["jikan:1", "anilist:22"]);
  assert.deepEqual(require("../src/kirariDomain").normalizeEntityIds(
    ["1", "22"], "animeIds", 5,
  ), ["1", "22"]);
  assert.throws(() => require("../src/kirariDomain").normalizeEntityIds(
    ["not-a-catalog-id"], "animeIds", 5,
  ));
  assert.throws(() => require("../src/kirariDomain").normalizeEntityIds(