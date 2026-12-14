// Read-only inspection of default User Library (SmartAlbumUserLibrary = 209)
// order via official PhotoKit. Outputs TAB-separated: creationEpoch\taddedEpoch
ObjC.import("Photos");

function run() {
  const opts = $.PHFetchOptions.alloc.init;
  const collections = $.PHAssetCollection.fetchAssetCollectionsWithTypeSubtypeOptions(
    2,
    209,
    opts
  );
  const lib = collections.firstObject;
  if (!lib || lib.isNil()) {
    throw Error("Unable to open SmartAlbumUserLibrary (subtype 209).");
  }
  const assets = $.PHAsset.fetchAssetsInAssetCollectionOptions(lib, opts);
  const rows = [];
  for (let i = 0; i < assets.count; i++) {
    const asset = assets.objectAtIndex(i);
    const created = asset.creationDate
      ? asset.creationDate.timeIntervalSince1970
      : "";
    const added = asset.addedDate
      ? asset.addedDate.timeIntervalSince1970
      : "";
    rows.push(created + "\t" + added);
  }
  return rows.join("\n");
}
