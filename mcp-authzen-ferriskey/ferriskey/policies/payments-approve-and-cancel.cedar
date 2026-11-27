// approve_payment, cancel_payment: payments_manager or payments_admin only.
// {{role}} is replaced by that realm role's id at bootstrap.
permit (
  principal,
  action == FerrisKey::Action::"call_tool",
  resource in FerrisKey::McpServer::"payments"
)
when {
  ["approve_payment", "cancel_payment"].contains(resource.tool) &&
  (principal in FerrisKey::Role::"{{payments_manager}}" ||
   principal in FerrisKey::Role::"{{payments_admin}}")
};
