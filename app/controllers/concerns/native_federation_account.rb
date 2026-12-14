# frozen_string_literal: true

module NativeFederationAccount
  private

  def federation_account(endpoint, username, id)
    return unless NativeFederationRead.enabled?(request, endpoint, params)

    actor = NativeFederationRead.instrument(endpoint) do
      if username.present?
        NativeFederationRead.local_actor(username, username: true)
      else
        NativeFederationRead.local_actor(id)
      end
    end
    raise Mastodon::Persistence::RecordNotFound if actor == :missing

    actor
  end
end
