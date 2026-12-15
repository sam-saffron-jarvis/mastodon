# frozen_string_literal: true

# The throttle may have read the bearer already. Each controller opts in for
# one exact request shape; the owner is still resolved by the API callbacks.
module Api::RequestTokenSnapshot
  private

  def doorkeeper_token
    return @doorkeeper_token if @using_request_snapshot
    return super if defined?(@doorkeeper_token) || !NativeApiAuth.request_snapshot_present?(request)
    return super unless request_snapshot_allowed?

    snapshot = NativeApiAuth.request_snapshot(request, path: request.path_info)
    return super unless snapshot

    @using_request_snapshot = true
    @native_api_auth_lookup = snapshot.lookup(lazy_everyone: true)
    @doorkeeper_token = @native_api_auth_lookup.token
  end

  def track_access_token_last_use(token)
    return super unless @using_request_snapshot && token.resource_owner_id

    NativeApiAuth.track_guarded_last_use(token, request)
  end
end
