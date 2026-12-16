# frozen_string_literal: true

module NativeTimeline
  class Actor
    def initialize(row)
      @row = row
    end

    delegate :id, :domain, :username, :url, :uri, :id_scheme, to: :@row

    def local? = domain.nil?
    def remote? = !local?
    def instance_actor? = id == -99
    def numeric_ap_id? = id_scheme == 1
    def object_type = :person
    def to_param = username
    def acct = local? ? username : "#{username}@#{domain}"
    def invalidated_username? = username.start_with?('! ')
    def pretty_username = invalidated_username? ? id.to_s : username

    def pretty_acct
      @pretty_acct ||= if invalidated_username?
                         "#{id}@handle.invalid"
                       elsif local?
                         username
                       else
                         "#{username}@#{Addressable::IDNA.to_unicode(domain)}"
                       end
    end
  end
end
