# frozen_string_literal: true

module Relationships::Follows::FollowerDigest
  def self.remote(id, url)
    url_prefix = url[Account::URL_PREFIX_RE]
    return if url_prefix.blank?

    Rails.cache.fetch("followers_hash:#{id}:#{url_prefix}/") do
      digest = "\x00" * 32
      identities(id).each do |account|
        next if account.domain.nil?

        uri = account.uri.to_s
        next unless uri == url_prefix || uri.start_with?("#{url_prefix}/")

        Xorcist.xor!(digest, ::Digest::SHA256.digest(uri))
      end
      digest.unpack1('H*')
    end
  end

  def self.local(id)
    Rails.cache.fetch("followers_hash:#{id}:local") do
      digest = "\x00" * 32
      identities(id).each do |account|
        next unless account.domain.nil?

        uri = account.id_scheme == Account::ID_SCHEMES.fetch('numeric_ap_id') ? ActivityPub::TagManager.instance.uri_for_account_id(account.id) : ActivityPub::TagManager.instance.uri_for_username(account.username)
        Xorcist.xor!(digest, ::Digest::SHA256.digest(uri))
      end
      digest.unpack1('H*')
    end
  end

  def self.identities(id)
    Follow.read { |db| Relationships::Follows::Queries::FollowerIdentities.call(db, account_id: id) }
  end
  private_class_method :identities
end
