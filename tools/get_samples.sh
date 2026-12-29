#!/bin/bash
# Downloads public-domain (CC0) DNGs from raw.pixls.us for the tests: about 85 MB into Samples/, which git ignores.
cd "$(dirname "$0")/.." && mkdir -p Samples && cd Samples || exit 1
get() {   # number at raw.pixls.us, sha256, file name there, file name here
    echo "$2  $4" | shasum -a 256 -c --status 2>/dev/null && return
    curl -sSfL --max-time 300 -o "$4" "https://raw.pixls.us/getfile.php/$1/nice/${3// /%20}" && echo "$2  $4" | shasum -a 256 -c || failed=1
}
get 4264 e91e77a4533ed7cce551d83330676ea5c47dd5e55fb38adda7819366afdbdfc2 "Apple - iPhone 12 Pro - 8bit (4:3).DNG" "iPhone 12 Pro ProRAW.dng"
get 1023 159326856c29073e845c3c5a9ecf98c6474f43ca15798a88ad5e2baecd0664b7 "Adobe DNG Converter - Canon EOS 5D Mark III - Lossy JPEG compression (3:2).DNG" "Lightroom.dng"
get 2835 75cc053e427c3ca2dfa8526dc6c9c77fdb265bc5d005af1fd408b5084250a9fc "Apple - iPhone 8 - 16bit (4:3).dng" "iPhone 8.dng"
get 3372 50bc64ee8cfbbfb6c0531e29ab428ff985506a16fe2d1d2e74656f21b54505f6 "Apple - iPhone XS - 16bit (4:3).dng" "iPhone XS ProCamera.dng"
get 7823 f33ddaf2a7fa70b395abced251faccea11100d2ab7e54ae0a6adbff043d72027 "DJI - FC4382 - 16bit (4:3).DNG" "DJI Mini 3.dng"
get 6168 6b921558944db5fdb4f1c63dc64919b6666ef700857a187e18500099c6e7c6c6 "Google - Pixel 7 Pro - 16bit (4:3).dng" "Pixel 7 Pro.dng"
exit ${failed:-0}
