"use strict";

// The chat projection stays a server-owned contract: domains emit an
// activity, chatCardWriter decides which system card it maps to, and
// writeAdminChatCard performs the Admin-style write against the Worker's
// Firestore gateway. No gameplay domain writes group chat messages itself.
const {
  cardFromActivity,
  postFromActivity,
} = require("../../functions/src/chatCardWriter.js");
const {
  adminChatCardDocument,
  writeAdminChatCard,
} = require("../../functions/src/groupChat.js");

module.exports = {
  cardFromActivity,
  adminChatCardDocument,
  postFromActivity,
  writeAdminChatCard,
};
