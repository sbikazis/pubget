// Worker deployment writes gameplay events but does not post chat cards; that
// path stays on the Firebase Functions deployment, which cannot be shipped
// without billing. Returning null keeps the shared leave domain side-effect free.
module.exports = { cardFromActivity: () => null };
