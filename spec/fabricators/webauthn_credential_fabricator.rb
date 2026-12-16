# frozen_string_literal: true

class FabricatedWebauthnCredential < WebauthnCredential
  def save!
    credential = WebauthnCredential.register_for_user(user_id, nickname:, public_key:, sign_count:, external_id:)
    raise Mastodon::Persistence::RecordInvalid, credential unless credential.persisted?

    self.id = credential.id
    self.created_at = credential.created_at
    self.updated_at = credential.updated_at
    self
  end
end

Fabricator(:webauthn_credential, from: FabricatedWebauthnCredential) do
  user_id { Fabricate(:user).id }
  external_id { Base64.urlsafe_encode64(SecureRandom.random_bytes(16)) }
  public_key { OpenSSL::PKey::EC.generate('prime256v1').public_key }
  nickname { sequence(:nickname) { |i| "USB Key number #{i}" } }
  sign_count 0
end
