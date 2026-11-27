// list_accounts, get_account, create_payment: any payments role.
// {{role}} is replaced by that realm role's id at bootstrap.
permit (
  principal,
  action == FerrisKey::Action::"call_tool",
  resource in FerrisKey::McpServer::"payments"
)
when {
  ["list_accounts", "get_account", "create_payment"].contains(resource.tool) &&
  (principal in FerrisKey::Role::"{{payments_user}}" ||
   principal in FerrisKey::Role::"{{payments_manager}}" ||
   principal in FerrisKey::Role::"{{payments_admin}}")
};
