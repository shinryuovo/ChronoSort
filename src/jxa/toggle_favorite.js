// Toggle favorite state for a batch of Photos assets via official PhotoKit.
// Usage: osascript -l JavaScript toggle_favorite.js <0|1> <UUID1> [UUID2 ...]
ObjC.import("Photos");

function run(args) {
  if (args.length < 2) {
    throw Error("Usage: toggle_favorite.js <0|1> <UUID1> [UUID2 ...]");
  }
  const status = $.PHPhotoLibrary.authorizationStatusForAccessLevel(2);
  if (status != 3) {
    throw Error(
      "Photos write authorization required (status=" +
        status +
        "). Grant Photos access to your terminal in System Settings > Privacy & Security > Photos."
    );
  }

  const targetFav = args[0] == "1";
  const ids = args.slice(1).map((uuid) => uuid + "/L0/001");
  const fetchOpts = $.PHFetchOptions.alloc.init;
  const assets = $.PHAsset.fetchAssetsWithLocalIdentifiersOptions($(ids), fetchOpts);

  if (assets.count != ids.length) {
    throw Error(
      "Asset count mismatch: PhotoKit returned " +
        assets.count +
        " of " +
        ids.length +
        " requested UUIDs"
    );
  }

  const toChange = [];
  for (let i = 0; i < assets.count; i++) {
    const asset = assets.objectAtIndex(i);
    if (asset.isHidden || !asset.canPerformEditOperation(2)) {
      throw Error("Asset is hidden or not editable at index " + i);
    }
    if (Boolean(asset.isFavorite) != targetFav) {
      toChange.push(asset);
    }
  }

  if (toChange.length > 0) {
    const err = Ref();
    const ok = $.PHPhotoLibrary.sharedPhotoLibrary.performChangesAndWaitError(
      function () {
        for (const asset of toChange) {
          $.PHAssetChangeRequest.changeRequestForAsset(asset).favorite = targetFav;
        }
      },
      err
    );
    if (!ok) {
      throw Error(
        "PhotoKit performChanges failed: " + ObjC.unwrap(err[0].localizedDescription)
      );
    }
  }

  return String(toChange.length);
}
