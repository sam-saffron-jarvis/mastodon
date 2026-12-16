# frozen_string_literal: true

require 'rails_helper'
require 'devise_two_factor/spec_helpers'

RSpec.describe User do
  subject { described_class.new(account: account) }

  let(:password) { 'abcd1234' }
  let(:account) { Fabricate(:account, username: 'alice') }

  it_behaves_like 'two_factor_backupable'

  describe 'otp_secret' do
    it 'encrypts the saved value' do
      user = Fabricate(:user, otp_secret: '123123123')

      user.reload

      expect(user.otp_secret).to eq '123123123'
      ciphertext = user.attributes_before_type_cast.fetch('otp_secret')
      expect(ciphertext).not_to eq('123123123')
      expect(Keypair.encryption_type.deserialize(ciphertext)).to eq('123123123')
    end
  end

  it 'keeps registration-only attributes out of persisted user hydration', :aggregate_failures do
    user = described_class.instantiate('id' => 17, email: 'alice@example.com', agreement: true, skip_sign_in_token: true)

    expect(user).to be_persisted
    expect(user).not_to be_changed
    expect(user.email).to eq('alice@example.com')
    expect(user.agreement).to be_nil
    expect(user.has_attribute?(:agreement)).to be true
    expect(user.attributes).not_to include('agreement', 'skip_sign_in_token')
  end

  it 'distinguishes preloaded misses from a later lookup and expires them on reload', :aggregate_failures do
    owner = Fabricate(:user)
    account = owner.account
    owner.preload_account(nil)
    account.preload_user(nil)

    expect(owner.account).to be_nil
    expect(account.user).to be_nil
    expect(owner.reload.account).to eq(account)
    expect(account.reload.user).to eq(owner)
  end

  it 'keeps an unsaved locale across a partial update without overwriting another writer', :aggregate_failures do
    user = Fabricate(:user, locale: 'en').reload
    user.locale = 'fr'

    allow(UserPersistence::Queries::Update).to receive(:call).and_call_original
    events = capture_notifications('sql.qsql') do
      expect(user.update_column(:disabled, true)).to be true
    end
    expect(events.map { |event| event.payload[:label] }).to eq(['UserPersistence::Queries::Update'])
    expect(UserPersistence::Queries::Update).to have_received(:call).with(anything, hash_including(changed: ['disabled'], disabled: true, locale: nil, encrypted_password: nil))
    expect(user.saved_changes).to eq('disabled' => [false, true])
    expect(user.will_save_change_to_locale?).to be true
    expect(described_class.find(user.id).locale).to eq('en')

    described_class.find(user.id).update_column(:time_zone, 'UTC')
    user.save!

    expect(user.saved_change_to_locale?).to be true
    expect(user.will_save_change_to_locale?).to be false
    expect(user.reload).to have_attributes(locale: 'fr', time_zone: 'UTC', disabled: true)
  end

  it 'does not let a stale password reset overwrite a newer reset token or the password', :aggregate_failures do
    user = Fabricate(:user)
    user.update_columns(reset_password_token: 'first_digest', reset_password_sent_at: Time.current)
    stale = described_class.find(user.id)
    digest = stale.encrypted_password
    user.update_column(:reset_password_token, 'new_digest')

    expect(stale.reset_password('replacement-password', 'replacement-password', expected_token: stale.reset_password_token)).to be false
    expect(stale.errors.of_kind?(:reset_password_token, :invalid)).to be true
    expect(user.reload).to have_attributes(reset_password_token: 'new_digest', encrypted_password: digest)
  end

  describe 'Associations' do
    it 'requires an account on registration' do
      user = Fabricate.build(:user, account: nil)
      expect(user).not_to be_valid
      expect(user.errors[:account]).to be_present
    end

    it 'persists a registration without an invite' do
      expect(Fabricate(:user, invite: nil).reload.invite).to be_nil
    end

    it 'leaves invite deletion to the owner foreign key and preserves other owners' do
      owner = Fabricate(:user)
      owned = Fabricate(:invite, user: owner)
      other = Fabricate(:invite)
      expect(Invite.for_owner(owner.id)).to eq([owned])
      expect(owned).not_to receive(:destroy)
      owner.destroy!
      expect(Invite.lookup(owned.id)).to be_nil
      expect(Invite.lookup(other.id)).to eq(other)
    end

    it 'rolls back browser revocation and dependent removal if the user delete fails' do
      owner = Fabricate(:user, invite_request_attributes: { text: 'Registration reason' })
      Fabricate(:login_activity, user: owner)
      session = Fabricate(:session_activation, user: owner)
      allow(redis).to receive(:publish)
      allow(UserQueries::Delete).to receive(:call).and_raise('delete failed')

      expect { owner.destroy! }.to raise_error('delete failed')

      expect(owner).to be_persisted
      expect(LoginActivity.count_for_user(owner.id)).to eq(1)
      expect(UserInviteRequest.for_user(owner.id)).to be_present
      expect(SessionActivation.for_cookie(session.session_id)).to eq(session)
      expect(Doorkeeper::AccessToken.find_by(id: session.access_token_id)).to be_present
      expect(redis).not_to have_received(:publish)
    end

    it 'does not swallow revocation errors and delete a still-active user' do
      owner = Fabricate(:user)
      session = Fabricate(:session_activation, user: owner)
      allow(SessionActivationQueries::DestroySelected).to receive(:call).and_raise('revocation failed')

      expect { owner.destroy }.to raise_error('revocation failed')
      expect(described_class.find(owner.id)).to eq(owner)
      expect(SessionActivation.for_cookie(session.session_id)).to eq(session)
    end

    it 'disconnects only the deleted user’s sessions after the user is gone' do
      session = Fabricate(:session_activation)
      other = Fabricate(:session_activation)
      owner = session.user
      allow(redis).to receive(:publish) do |channel, payload|
        expect(described_class.find_by(id: owner.id)).to be_nil
        expect(channel).to eq("timeline:access_token:#{session.access_token_id}")
        expect(payload).to eq({ event: :kill }.to_json)
      end

      owner.destroy!
      expect(redis).to have_received(:publish).once
      expect(SessionActivation.for_cookie(other.session_id)).to eq(other)
      expect(owner.destroy).to be(false)
    end

    it 'removes login history when the owning user is destroyed' do
      user = Fabricate(:user)
      Fabricate(:login_activity, user:)
      Fabricate(:login_activity)

      expect { user.destroy }.to change { LoginActivity.count_for_user(user.id) }.from(1).to(0)
    end

    it 'deletes the registration request with its user' do
      owner = Fabricate(:user, invite_request_attributes: { text: 'Registration reason' })
      request = owner.reload.invite_request
      expect(request).to be_a(UserInviteRequest)
      expect(request.user).to eq(owner)
      expect { owner.destroy! }.to change { UserInviteRequest.for_user(owner.id)&.text }.from('Registration reason').to(nil)
    end

    describe 'invite' do
      let(:invite) { Fabricate(:invite) }

      it 'increments invite uses on creation but does not decrement it on deletion' do
        expect { Fabricate(:user, email: 'alice@example.com', invite: invite) }
          .to change { invite.reload.uses }.by(1)

        expect { described_class.find_by(email: 'alice@example.com').destroy }
          .to_not(change { invite.reload.uses })
      end
    end
  end

  describe 'Validations' do
    it 'checks the email owner without hydrating a user or rejecting the current owner', :aggregate_failures do
      owner = Fabricate(:user, email: 'owner@example.com')
      other = Fabricate.build(:user, email: '  OWNER@example.com  ')

      events = capture_notifications('sql.qsql') do
        expect(owner).to be_valid
        expect(other).not_to be_valid
      end

      expect(other.errors.of_kind?(:email, :taken)).to be true
      labels = events.map { |event| event.payload[:label] }
      expect(labels.count('UserQueries::IdByEmail')).to eq(2)
      expect(labels).not_to include('UserQueries::FindByEmail')
    end

    it { is_expected.to_not allow_value('john@').for(:email) }

    it 'is valid with an invalid e-mail that has already been saved' do
      user = Fabricate.build(:user, email: 'invalid-email')
      user.save(validate: false)
      expect(user.valid?).to be true
    end

    it { is_expected.to allow_value('admin@localhost').for(:email) }

    context 'when registration form time is present' do
      subject { Fabricate.build :user }

      before { stub_const 'RegistrationFormTimeValidator::REGISTRATION_FORM_MIN_TIME', 3.seconds }

      it { is_expected.to allow_value(10.seconds.ago).for(:registration_form_time) }
      it { is_expected.to_not allow_value(1.second.ago).for(:registration_form_time).against(:base) }
    end

    context 'when invite request is required by settings' do
      before do
        Setting.require_invite_text = true
        Setting.registrations_mode = 'none'
        subject.invite_id = nil
        subject.external = false
        subject.bypass_registration_checks = false
      end

      it { is_expected.to_not allow_values(nil).for(:invite_request) }
    end
  end

  describe 'Normalizations' do
    describe 'locale' do
      it { is_expected.to_not normalize(:locale).from('en') }
      it { is_expected.to normalize(:locale).from('toto').to(nil) }
    end

    describe 'time_zone' do
      it { is_expected.to_not normalize(:time_zone).from('UTC') }
      it { is_expected.to normalize(:time_zone).from('toto').to(nil) }
    end

    describe 'chosen_languages' do
      it { is_expected.to normalize(:chosen_languages).from(['en', 'fr', '']).to(%w(en fr)) }
      it { is_expected.to normalize(:chosen_languages).from(['']).to(nil) }
    end
  end

  describe 'Nesting' do
    it 'accepts the nested request text without accepting an alternate owner' do
      user = Fabricate.build(:user)
      user.invite_request_attributes = { 'text' => 'My reason', 'user_id' => 123 }
      expect(user.invite_request.text).to eq('My reason')
      expect(user.invite_request.user).to equal(user)
    end
  end

  describe '.last' do
    it 'returns the highest user ID rather than the newest creation time' do
      Fabricate(:user, created_at: 1.day.ago)
      highest_id = Fabricate(:user, created_at: 2.days.ago)

      expect(described_class.last).to eq(highest_id)
    end
  end

  describe 'account discovery from user data', :inline_jobs do
    it 'omits suspended and deleting accounts when finding active feed candidates' do
      suspended_account = Fabricate(:account, suspended_at: 10.days.ago)
      non_suspended_account = Fabricate(:account, suspended_at: nil)
      deleted_account = Fabricate(:account, requested_deletion_at: 10.days.ago)
      [suspended_account, non_suspended_account, deleted_account].each { |account| Fabricate(:user, account:) }

      accounts = FeedMaintenance.each_active_account_batch(User::Activity::ACTIVE_DURATION.ago).flat_map(&:itself)

      expect(accounts).to include(non_suspended_account).and not_include(suspended_account, deleted_account)
    end

    it 'finds accounts whose owner email starts with the admin search term' do
      specified = Fabricate(:user, email: 'specified@spec')
      Fabricate(:user, email: 'unspecified@spec')

      expect(AccountFilter.new(email: 'specified').page(1)).to contain_exactly(specified.account)
    end

    it 'finds each matching account once when more than one known IP is in the subnet' do
      matching = Fabricate(:user)
      other = Fabricate(:user)
      Fabricate(:session_activation, user: matching, ip: '2160:2160::22', session_id: '1')
      Fabricate(:session_activation, user: matching, ip: '2160:2160::23', session_id: '2')
      Fabricate(:session_activation, user: other, ip: '2160:8888::24', session_id: '3')
      Fabricate(:session_activation, user: other, ip: '2160:8888::25', session_id: '4')

      expect(AccountFilter.new(ip: '2160:2160::/32').page(1)).to contain_exactly(matching.account)
    end
  end

  describe 'email domains denylist integration' do
    around do |example|
      original = Rails.configuration.x.email_domains_denylist

      Rails.configuration.x.email_domains_denylist = 'mvrht.com'

      example.run

      Rails.configuration.x.email_domains_denylist = original
    end

    it 'allows a user with an email domain that is not on the denylist to be created' do
      user = described_class.new(email: 'foo@example.com', account: account, password: password, agreement: true)

      expect(user).to be_valid
    end

    it 'does not allow a user with an email domain on the deylist to be created' do
      user = described_class.new(email: 'foo@mvrht.com', account: account, password: password, agreement: true)

      expect(user).to_not be_valid
    end

    it 'does not allow a user with an email where the subdomain is on the denylist to be created' do
      user = described_class.new(email: 'foo@mvrht.com.topdomain.tld', account: account, password: password, agreement: true)

      expect(user).to_not be_valid
    end
  end

  describe '#email_domain' do
    subject { described_class.new(email: email).email_domain }

    context 'when value is nil' do
      let(:email) { nil }

      it { is_expected.to be_nil }
    end

    context 'when value is blank' do
      let(:email) { '' }

      it { is_expected.to be_nil }
    end

    context 'when value has valid domain' do
      let(:email) { 'user@host.example' }

      it { is_expected.to eq('host.example') }
    end

    context 'when value has no split' do
      let(:email) { 'user$host.example' }

      it { is_expected.to be_nil }
    end
  end

  describe 'sign-in activity' do
    context 'with an existing user' do
      let!(:user) { Fabricate :user, last_sign_in_at: 10.days.ago, current_sign_in_at:, sign_in_count: 123 }
      let(:current_sign_in_at) { 1.hour.ago.floor(6) }

      context 'with new sign in false' do
        it 'updates timestamps but not counts' do
          expect { UserSecurity::SignInActivity.record(user) }
            .to change(user, :last_sign_in_at).to(current_sign_in_at)
            .and change(user, :current_sign_in_at)
            .and not_change(user, :sign_in_count)
        end
      end

      context 'with new sign in true' do
        it 'updates timestamps and counts' do
          expect { UserSecurity::SignInActivity.record(user, new_sign_in: true) }
            .to change(user, :last_sign_in_at).to(current_sign_in_at)
            .and change(user, :current_sign_in_at)
            .and change(user, :sign_in_count).by(1)
        end
      end

      it 'records both sign-ins from snapshots that initially had the same count', :aggregate_failures do
        stale = described_class.find(user.id)
        first_time = 1.minute.ago
        travel_to(first_time) { UserSecurity::SignInActivity.record(user, new_sign_in: true) }

        UserSecurity::SignInActivity.record(stale, new_sign_in: true)

        expect(stale.sign_in_count).to eq(125)
        expect(user.reload).to have_attributes(sign_in_count: 125, last_sign_in_at: first_time.change(usec: 0))
      end

      it 'does not flush edited profile fields during an activity write', :aggregate_failures do
        stale = described_class.find(user.id)
        stale.locale = 'fr'
        user.update!(locale: 'de')

        UserSecurity::SignInActivity.record(stale)

        expect(user.reload.locale).to eq('de')
        expect(stale.locale_changed?).to be true
      end

      context 'when the previous sign-in was outside the active window' do
        let(:current_sign_in_at) { (User::Activity::ACTIVE_DURATION + 1.day).ago }

        it 'records the login, marks the feed and queues one regeneration', :aggregate_failures do
          allow(ActivityTracker).to receive(:record).and_call_original

          UserSecurity::SignInActivity.record(user, new_sign_in: true)
          UserSecurity::SignInActivity.record(user, new_sign_in: true)

          expect(ActivityTracker).to have_received(:record).with('activity:logins', user.id).twice
          expect(HomeFeed.new(user.account)).to be_regenerating
          expect(RegenerationWorker).to have_enqueued_sidekiq_job(user.account_id).once
        end
      end

      context 'when the user does not have a current_sign_in_at value' do
        let(:current_sign_in_at) { nil }

        before { travel_to(1.minute.ago) }

        it 'updates last sign in to now' do
          expect { UserSecurity::SignInActivity.record(user) }
            .to change(user, :last_sign_in_at).to(Time.now.utc)
        end
      end
    end

    context 'with a new user' do
      let(:user) { Fabricate.build :user }

      before { allow(ActivityTracker).to receive(:record) }

      it 'does not persist the user' do
        expect { UserSecurity::SignInActivity.record(user) }
          .to_not change(user, :persisted?).from(false)
        expect(ActivityTracker)
          .to_not have_received(:record).with('activity:logins', anything)
      end
    end
  end

  describe '#invited?' do
    subject { user.invited? }

    let(:user) { Fabricate.build :user }

    context 'when invite is present' do
      before { user.invite = Fabricate(:invite) }

      it { is_expected.to be(true) }
    end

    context 'when invite is not present' do
      before { user.invite = nil }

      it { is_expected.to be(false) }
    end
  end

  describe '#valid_invitation?' do
    subject { user.valid_invitation? }

    let(:user) { Fabricate.build :user }
    let(:invite) { Fabricate :invite }

    context 'when invite is present' do
      before { user.invite = invite }

      context 'when invite is valid for use' do
        before { allow(invite).to receive(:valid_for_use?).and_return(true) }

        it { is_expected.to be(true) }
      end

      context 'when invite is not valid for use' do
        before { allow(invite).to receive(:valid_for_use?).and_return(false) }

        it { is_expected.to be(false) }
      end
    end
  end

  describe '#invite_code=' do
    let(:user) { Fabricate.build :user }

    before { user.invite_code = code }

    context 'when code is nil' do
      let(:code) { nil }

      it 'sets invite code to nil and does not populate invite' do
        expect(user.invite)
          .to be_nil
        expect(user.invite_code)
          .to be_nil
      end
    end

    context 'when code is present but does not match an invite' do
      let(:code) { 'ABC123' }

      it 'sets invite code to value and does not populate invite' do
        expect(user.invite)
          .to be_nil
        expect(user.invite_code)
          .to eq(code)
      end
    end

    context 'when code is present and does match an invite' do
      let(:code) { invite.code }
      let(:invite) { Fabricate :invite }

      it 'sets invite code to value and populates invite' do
        expect(user.invite)
          .to eq(invite)
        expect(user.invite_code)
          .to eq(code)
      end
    end
  end

  describe 'external provider sign-in' do
    it 'resolves a linked identity without reassigning it to an existing session', :aggregate_failures do
      linked = Fabricate(:user)
      signed_in = Fabricate(:user)
      identity = Fabricate(:identity, user: linked, uid: '123', provider: 'cas')
      auth = OmniAuth::AuthHash.new(uid: identity.uid, provider: identity.provider)

      result = UserRegistration::ProviderSignIn.resolve(auth, signed_in_user: signed_in)

      expect(result).to eq(signed_in)
      expect(Identity.find(identity.id).user).to eq(linked)
    end
  end

  describe 'signup approval policy' do
    it 'requires manual approval for an IP rule even with a bypassing invite', :aggregate_failures do
      role = Fabricate(:user_role, permissions: UserRole::FLAGS.fetch(:invite_bypass_approval))
      invite = Fabricate(:invite, user: Fabricate(:user, role:))
      expect(invite).to be_bypass_approval
      user = Fabricate.build(:user, invite:, sign_up_ip: '192.0.2.5')
      Setting.registrations_mode = 'open'
      Fabricate(:ip_block, ip: '192.0.2.0/24', severity: :sign_up_requires_approval)
      allow(user).to receive(:email_domain).and_call_original

      UserRegistration::Approval.apply_signup_policy(user)

      expect(user).not_to be_approved
      expect(user).not_to have_received(:email_domain)
    end
  end

  describe '#approve!' do
    subject { user.approve! }

    around do |example|
      queue_adapter = ActiveJob::Base.queue_adapter
      example.run
      ActiveJob::Base.queue_adapter = queue_adapter
    end

    before do
      Setting.registrations_mode = 'approved'
      allow(TriggerWebhookWorker).to receive(:perform_async)
    end

    context 'when the user is already confirmed' do
      let(:user) { Fabricate(:user, confirmed_at: Time.now.utc, approved: false) }

      it 'sets the approved flag and triggers `account.approved` web hook' do
        expect { subject }.to change { user.reload.approved? }.to(true)

        expect(TriggerWebhookWorker).to have_received(:perform_async).with('account.approved', 'Account', user.account_id).once
      end
    end

    context 'when the user is not confirmed' do
      let(:user) { Fabricate(:user, confirmed_at: nil, approved: false) }

      it 'sets the approved flag and does not trigger web hook' do
        expect { subject }.to change { user.reload.approved? }.to(true)

        expect(TriggerWebhookWorker).to_not have_received(:perform_async).with('account.approved', 'Account', user.account_id)
      end

      context 'when the user is disabled' do
        let(:user) { Fabricate(:user, confirmed_at: nil, approved: false, disabled: true) }

        it 'sets the approved flag, enables the account, sends a mail but does not trigger web hook' do
          ActiveJob::Base.queue_adapter = :test

          expect { subject }
            .to change { user.reload.approved? }.to(true)
            .and change(user, :disabled?).to(false)
            .and change(user, :confirmation_token).from(nil)
            .and change(user, :confirmation_sent_at).from(nil)
            .and enqueue_job(ActionMailer::MailDeliveryJob)

          expect(TriggerWebhookWorker).to_not have_received(:perform_async).with('account.approved', 'Account', user.account_id)
        end
      end
    end
  end

  describe 'disabling OTP' do
    it 'uses the locked key set and preserves unrelated changes made by another request', :aggregate_failures do
      user = Fabricate(:user, otp_required_for_login: true, otp_secret: 'oldotpcode', otp_backup_codes: %w(backup))
      stale = described_class.find(user.id)
      stale.preload_security_keys([])
      user.update!(locale: 'fr')
      key = Fabricate(:webauthn_credential, user_id: user.id)

      expect(UserSecurity::TwoFactorSettings.disable_otp!(stale)).to eq(:otp_disabled)

      expect(stale).to have_attributes(otp_enabled?: false, otp_secret: nil)
      expect(user.reload).to have_attributes(otp_enabled?: false, otp_secret: nil, otp_backup_codes: %w(backup), locale: 'fr')
      expect(user.registered_security_keys).to eq([key])
    end

    it 'clears recovery codes when OTP was the last second factor', :aggregate_failures do
      user = Fabricate(:user, otp_required_for_login: true, otp_secret: 'oldotpcode', otp_backup_codes: %w(backup))

      expect(UserSecurity::TwoFactorSettings.disable_otp!(user)).to eq(:two_factor_disabled)
      expect(user.reload).to have_attributes(otp_enabled?: false, otp_secret: nil, otp_backup_codes: [])
    end

    it 'leaves stored settings alone when OTP is already disabled', :aggregate_failures do
      user = Fabricate(:user, otp_required_for_login: false, otp_backup_codes: %w(backup))

      expect(UserSecurity::TwoFactorSettings.disable_otp!(user)).to be_nil
      expect(user.reload).to have_attributes(otp_enabled?: false, otp_secret: nil, otp_backup_codes: %w(backup))
    end
  end

  describe '#send_confirmation_instructions' do
    around do |example|
      queue_adapter = ActiveJob::Base.queue_adapter
      example.run
      ActiveJob::Base.queue_adapter = queue_adapter
    end

    it 'delivers confirmation instructions later' do
      user = Fabricate(:user)
      ActiveJob::Base.queue_adapter = :test

      expect { user.send_confirmation_instructions }.to have_enqueued_job(ActionMailer::MailDeliveryJob)
    end

    context 'with a disabled unconfirmed user' do
      it 'does not send a mail nor generates a confirmation token' do
        ActiveJob::Base.queue_adapter = :test

        user = Fabricate(:user, disabled: true, approved: false, confirmed_at: nil)

        expect { user.send_confirmation_instructions }
          .to_not have_enqueued_job(ActionMailer::MailDeliveryJob)

        expect(user.reload)
          .to have_attributes(
            confirmed_at: nil,
            confirmation_token: nil,
            confirmation_sent_at: nil
          )
      end
    end
  end

  describe '#mails_disabled?' do
    subject { user.mails_disabled? }

    context 'with a disabled unconfirmed user' do
      let(:user) { Fabricate(:user, disabled: true, approved: false, confirmed_at: nil) }

      it { is_expected.to be true }
    end

    context 'with a pending user that is not disabled' do
      let(:user) { Fabricate(:user, disabled: false, approved: false, confirmed_at: nil) }

      it { is_expected.to be false }
    end
  end

  describe 'settings' do
    it 'queues the old settings for feed rebuilding, without loading the new settings again', :aggregate_failures do
      user = Fabricate(:user, settings: { display_own_posts: false, display_own_boosts: true })
      MultiMergeIntoOwnHomeWorker.clear
      user.settings.update(display_own_posts: true, display_own_boosts: false)
      allow(UserSettingsSerializer).to receive(:load).and_call_original

      user.save!

      expect(MultiMergeIntoOwnHomeWorker).to have_enqueued_sidekiq_job(user.account_id, false, true).once
      expect(UserSettingsSerializer).to have_received(:load).once
      expect(user.reload.settings).to have_attributes(display_own_posts: true, display_own_boosts: false)
    end

    it 'does not queue feed rebuilding for an unrelated user edit' do
      user = Fabricate(:user)
      MultiMergeIntoOwnHomeWorker.clear
      user.update!(locale: 'fr')

      expect(MultiMergeIntoOwnHomeWorker).not_to have_enqueued_sidekiq_job
    end

    it 'merges independent edits and rebuilds from the previously stored feed settings', :aggregate_failures do
      user = Fabricate(:user, settings: { display_own_posts: true, display_own_boosts: false })
      stale = described_class.find(user.id)
      user.update!(settings_attributes: { 'web.trends' => false, display_own_boosts: true })
      MultiMergeIntoOwnHomeWorker.clear

      stale.update!(settings_attributes: { display_own_posts: false })

      expect(stale.settings).to have_attributes(display_own_posts: false, display_own_boosts: true, 'web.trends' => false)
      expect(stale.saved_change_to_settings?).to be true
      expect(user.reload.settings.as_json).to include(display_own_posts: false, display_own_boosts: true, 'web.trends': false)
      expect(MultiMergeIntoOwnHomeWorker).to have_enqueued_sidekiq_job(user.account_id, true, true).once
    end

    it 'does not persist a default settings document when settings were only read', :aggregate_failures do
      user = Fabricate(:user)
      expect(user.settings.display_own_posts).to be true
      MultiMergeIntoOwnHomeWorker.clear

      writes = capture_notifications('sql.qsql') { user.save! }

      expect(writes.map { |event| event.payload[:label] }).not_to include('UserPersistence::Queries::Update')
      expect(user.saved_change_to_settings?).to be false
      expect(MultiMergeIntoOwnHomeWorker).not_to have_enqueued_sidekiq_job
    end

    it 'keeps validation errors and leaves an invalid preference edit unsaved', :aggregate_failures do
      user = Fabricate(:user)
      user.email = 'invalid address'

      expect(user.update_preferences(settings_attributes: { display_own_posts: false })).to be false
      expect(user.errors.of_kind?(:email, :invalid)).to be true
      expect(user.settings.display_own_posts).to be false
      expect(described_class.find(user.id).settings.display_own_posts).to be true
    end

    it 'does not write or rebuild when the stored setting already matches the submitted value', :aggregate_failures do
      user = Fabricate(:user, settings: { display_own_posts: false })
      MultiMergeIntoOwnHomeWorker.clear

      events = capture_notifications('sql.qsql') do
        user.update_preferences(settings_attributes: { display_own_posts: '0' })
      end

      expect(events.map { |event| event.payload[:label] }).not_to include('UserPersistence::Queries::Update')
      expect(user.saved_change_to_settings?).to be false
      expect(MultiMergeIntoOwnHomeWorker).not_to have_enqueued_sidekiq_job
    end

    it 'does not enqueue feed work when the enclosing transaction rolls back', :aggregate_failures do
      user = Fabricate(:user)
      MultiMergeIntoOwnHomeWorker.clear

      ApplicationRecord.transaction(requires_new: true) do
        user.update!(settings_attributes: { display_own_posts: false })
        expect(MultiMergeIntoOwnHomeWorker).not_to have_enqueued_sidekiq_job
        raise ActiveRecord::Rollback
      end

      expect(user.reload.settings.display_own_posts).to be true
      expect(MultiMergeIntoOwnHomeWorker).not_to have_enqueued_sidekiq_job
    end

    it 'is instance of UserSettings' do
      user = Fabricate(:user)
      expect(user.settings).to be_a UserSettings
    end
  end

  describe 'standalone user removal', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'restores the user on outer rollback and disconnects once on a successful retry' do
      session = Fabricate(:session_activation)
      owner = session.user
      allow(redis).to receive(:publish)

      with_standalone_writer do |source|
        source.transaction do
          owner.destroy!
          expect(owner).to be_destroyed
          expect(described_class.find_by(id: owner.id)).to be_nil
          expect(redis).not_to have_received(:publish)
          raise Mastodon::Persistence::Rollback
        end
        expect(owner).to be_persisted
        expect(SessionActivation.for_cookie(session.session_id)).to eq(session)
        expect(redis).not_to have_received(:publish)
        owner.destroy!
      end

      expect(described_class.find_by(id: owner.id)).to be_nil
      expect(redis).to have_received(:publish).with("timeline:access_token:#{session.access_token_id}", { event: :kill }.to_json).once
    end
  end

  describe 'standalone preferences', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'rebases on the stored settings and waits for the outer commit before queuing feed work', :aggregate_failures do
      user = Fabricate(:user)
      stale = described_class.find(user.id)
      role = Fabricate(:user_role)
      user.update!(role:, settings_attributes: { display_own_boosts: true })
      MultiMergeIntoOwnHomeWorker.clear

      with_standalone_writer do |source|
        source.transaction do
          stale.update_preferences(settings_attributes: { display_own_posts: false }, raise_error: true)
          expect(MultiMergeIntoOwnHomeWorker).not_to have_enqueued_sidekiq_job
        end
      end

      expect(MultiMergeIntoOwnHomeWorker).to have_enqueued_sidekiq_job(user.account_id, true, true).once
      expect(user.reload.role_id).to eq(role.id)
      expect(user.settings.as_json).to include(display_own_boosts: true, display_own_posts: false)
    end

    it 'keeps a failed settings edit pending on the user without committing or queuing it', :aggregate_failures do
      user = Fabricate(:user)
      MultiMergeIntoOwnHomeWorker.clear

      with_standalone_writer do |source|
        source.transaction do
          user.update_preferences(settings_attributes: { display_own_posts: false }, raise_error: true)
          raise Mastodon::Persistence::Rollback
        end
      end

      expect(MultiMergeIntoOwnHomeWorker).not_to have_enqueued_sidekiq_job
      expect(user.saved_change_to_settings?).to be false
      expect(user.settings.display_own_posts).to be false
      expect(described_class.find(user.id).settings.display_own_posts).to be true
    end

    it 'retries all settings edits after two saves in one rolled-back transaction', :aggregate_failures do
      user = Fabricate(:user)
      MultiMergeIntoOwnHomeWorker.clear

      with_standalone_writer do |source|
        source.transaction do
          user.update_preferences(settings_attributes: { display_own_posts: false }, raise_error: true)
          user.update_preferences(settings_attributes: { display_own_boosts: true }, raise_error: true)
          raise Mastodon::Persistence::Rollback
        end

        expect(user.saved_change_to_settings?).to be false
        expect(user.settings).to have_attributes(display_own_posts: false, display_own_boosts: true)
        expect(MultiMergeIntoOwnHomeWorker).not_to have_enqueued_sidekiq_job
        expect(described_class.find(user.id).settings.as_json).to be_empty
        described_class.find(user.id).update!(settings_attributes: { default_language: 'fr' })
        user.save!
      end

      expect(user.reload.settings.as_json).to eq(display_own_posts: false, display_own_boosts: true, default_language: 'fr')
    end

    it 'keeps later edits when an inner savepoint and then the outer transaction roll back', :aggregate_failures do
      user = Fabricate(:user, settings: { default_language: 'en' }).reload

      with_standalone_writer do |source|
        source.transaction do
          user.update!(settings_attributes: { display_own_posts: false, default_language: 'fr' })
          source.transaction(requires_new: true) do
            user.settings[:default_language] = nil
            user.save!
            raise Mastodon::Persistence::Rollback
          end

          expect(user.saved_change_to_settings?).to be true
          expect(described_class.find(user.id).settings.default_language).to eq('fr')
          expect(user.settings.default_language).to be_nil
          raise Mastodon::Persistence::Rollback
        end

        expect(user.saved_change_to_settings?).to be false
        expect(described_class.find(user.id).settings.as_json).to eq(default_language: 'en')
        user.save!
      end

      expect(user.reload.settings.as_json).to eq(display_own_posts: false)
    end

    it 'keeps a later full replacement and subsequent edits when retrying after rollback', :aggregate_failures do
      user = Fabricate(:user, settings: { default_language: 'en' }).reload

      with_standalone_writer do |source|
        source.transaction do
          user.update!(settings_attributes: { email_subscriptions: true })
          user.update!(settings: { display_own_posts: false })
          user.update!(settings_attributes: { display_own_boosts: true })
          raise Mastodon::Persistence::Rollback
        end

        expect(user.saved_change_to_settings?).to be false
        expect(described_class.find(user.id).settings.as_json).to eq(default_language: 'en')
        user.save!
      end

      expect(user.reload.settings.as_json).to eq(display_own_posts: false, display_own_boosts: true)
    end
  end

  describe '#setting_default_privacy' do
    it 'returns default privacy setting if user has configured' do
      user = Fabricate(:user)
      user.settings[:default_privacy] = 'unlisted'
      expect(user.setting_default_privacy).to eq 'unlisted'
    end

    it "returns 'private' if user has not configured default privacy setting and account is locked" do
      user = Fabricate(:account, locked: true).user
      expect(user.setting_default_privacy).to eq 'private'
    end

    it "returns 'public' if user has not configured default privacy setting and account is not locked" do
      user = Fabricate(:account, locked: false).user
      expect(user.setting_default_privacy).to eq 'public'
    end
  end

  describe 'allowlist integration' do
    around do |example|
      original = Rails.configuration.x.email_domains_allowlist

      Rails.configuration.x.email_domains_allowlist = 'mastodon.space'

      example.run

      Rails.configuration.x.email_domains_allowlist = original
    end

    it 'does not allow a user to be created when their email is not on the allowlist' do
      user = described_class.new(email: 'foo@example.com', account: account, password: password, agreement: true)
      expect(user).to_not be_valid
    end

    it 'allows a user to be created when their email is on the allowlist' do
      user = described_class.new(email: 'foo@mastodon.space', account: account, password: password, agreement: true)
      expect(user).to be_valid
    end

    it 'does not allow a user with an email subdomain included on the top level domain allowlist to be created' do
      user = described_class.new(email: 'foo@mastodon.space.userdomain.com', account: account, password: password, agreement: true)
      expect(user).to_not be_valid
    end

    context 'with a subdomain on the denylist' do
      around do |example|
        original = Rails.configuration.x.email_domains_denylist
        example.run
        Rails.configuration.x.email_domains_denylist = original
      end

      it 'does not allow a user to be created with an email subdomain on the denylist even if the top domain is on the allowlist' do
        Rails.configuration.x.email_domains_denylist = 'denylisted.mastodon.space'

        user = described_class.new(email: 'foo@denylisted.mastodon.space', account: account, password: password)
        expect(user).to_not be_valid
      end
    end
  end

  describe UserSecurity::DeveloperAppToken do
    let(:user) { Fabricate(:user) }

    context 'when user owns app but does not have tokens' do
      let(:app) { Fabricate(:application, owner: user) }

      it 'creates and returns a persisted token' do
        expect { UserSecurity::DeveloperAppToken.fetch_or_create(app, owner_id: user.id) }
          .to change { OAuthTokenCounts.for_application(user.id, app.id) }.by(1)
      end
    end

    context 'when user owns app and already has tokens' do
      let(:app) { Fabricate(:application, owner: user) }
      let!(:token) { Fabricate :access_token, application: app, resource_owner_id: user.id }

      it 'returns a persisted token' do
        expect(UserSecurity::DeveloperAppToken.fetch_or_create(app, owner_id: user.id))
          .to be_a(Doorkeeper::AccessToken)
          .and eq(token)
      end
    end

    context 'when user does not own app' do
      let(:app) { Fabricate(:application) }

      it 'returns nil' do
        expect(UserSecurity::DeveloperAppToken.fetch_or_create(app, owner_id: user.id))
          .to be_nil
      end
    end

    context 'when app is nil' do
      it 'returns nil' do
        expect(UserSecurity::DeveloperAppToken.fetch_or_create(nil, owner_id: user.id))
          .to be_nil
      end
    end
  end

  describe '#disable!' do
    subject(:user) { Fabricate(:user, disabled: false, current_sign_in_at: current_sign_in_at, last_sign_in_at: nil) }

    let(:current_sign_in_at) { Time.zone.now }

    it 'disables user' do
      allow(redis).to receive(:publish)

      user.disable!

      expect(user).to have_attributes(disabled: true)

      expect(redis)
        .to have_received(:publish).with("timeline:system:#{user.account.id}", { event: :kill }.to_json).once
    end

    it 'does not close the stream when disabling the login fails', :aggregate_failures do
      user.email = 'invalid-email'
      allow(redis).to receive(:publish)

      expect { UserSecurity::LoginAccess.disable!(user) }.to raise_error(Mastodon::Persistence::RecordInvalid)
      expect(user.reload).not_to be_disabled
      expect(redis).not_to have_received(:publish)
    end
  end

  describe 'revoking OAuth access' do
    subject(:user) { Fabricate(:user, disabled: false, current_sign_in_at: current_sign_in_at, last_sign_in_at: nil) }

    let(:current_sign_in_at) { Time.zone.now }

    let!(:token) { Fabricate(:accessible_access_token, resource_owner_id: user.id) }

    let(:redis_pipeline_stub) { instance_double(Redis::PipelinedConnection, publish: nil) }

    before do
      allow(redis)
        .to receive(:pipelined)
        .and_yield(redis_pipeline_stub)
    end

    it 'revokes tokens' do
      UserSecurity::PasswordChange.revoke_oauth!(user)

      expect(redis_pipeline_stub)
        .to have_received(:publish).with("timeline:access_token:#{token.id}", { event: :kill }.to_json).once

      expect(token.reload.revoked?).to be true
    end
  end

  describe 'enabling login access' do
    subject(:user) { Fabricate(:user, disabled: true) }

    around do |example|
      queue_adapter = ActiveJob::Base.queue_adapter
      example.run
      ActiveJob::Base.queue_adapter = queue_adapter
    end

    it 'enables user without sending spurious mails' do
      ActiveJob::Base.queue_adapter = :test

      expect { UserSecurity::LoginAccess.enable!(user) }
        .to change { user.reload.disabled? }.to(false)
        .and have_enqueued_job(ActionMailer::MailDeliveryJob).exactly(0).times
    end

    context 'when the user had mails disabled' do
      subject(:user) { Fabricate(:user, disabled: true, confirmed_at: nil, approved: false) }

      it 'enables user and sends confirmation mail' do
        ActiveJob::Base.queue_adapter = :test

        expect { UserSecurity::LoginAccess.enable!(user) }
          .to change(user, :disabled?).to(false)
          .and change(user, :confirmation_token).from(nil)
          .and change(user, :confirmation_sent_at).from(nil)
          .and enqueue_job(ActionMailer::MailDeliveryJob)
      end
    end
  end

  describe 'administrative password reset' do
    subject(:user) { Fabricate(:user, password: original_password) }

    let(:original_password) { 'foobar12345' }

    let!(:session_activation) { Fabricate(:session_activation, user: user) }
    let!(:access_token) { Fabricate(:access_token, resource_owner_id: user.id) }
    let!(:web_push_subscription) { Fabricate(:web_push_subscription, access_token: access_token) }

    let(:redis_pipeline_stub) { instance_double(Redis::PipelinedConnection, publish: nil) }

    before { stub_redis }

    it 'does not revoke sessions or OAuth access when the replacement password is invalid', :aggregate_failures do
      expect { UserSecurity::PasswordChange.replace!(user, 'short') }.to raise_error(Mastodon::Persistence::RecordInvalid)

      expect(user.reload).to be_valid_password(original_password)
      expect(session_activation.reload).to be_persisted
      expect(access_token.reload).not_to be_revoked
      expect(web_push_subscription.reload).to be_persisted
      expect(redis_pipeline_stub).not_to have_received(:publish)
    end

    it 'changes the password immediately and revokes related access' do
      expect { UserSecurity::PasswordChange.admin_reset!(user) }
        .to remove_activated_sessions
        .and remove_active_user_tokens
        .and remove_user_web_subscriptions

      expect(user)
        .to_not be_valid_password(original_password)
      expect { session_activation.reload }
        .to raise_error(ActiveRecord::RecordNotFound)
      expect { web_push_subscription.reload }
        .to raise_error(ActiveRecord::RecordNotFound)
      expect(redis_pipeline_stub)
        .to have_received(:publish).with("timeline:access_token:#{access_token.id}", { event: :kill }.to_json).once
    end

    def remove_activated_sessions
      change { SessionActivation.recent_for_user(user.id).count }.to(0)
    end

    def remove_active_user_tokens
      change { OAuthTokenCounts.active_for(user.id) }.to(0)
    end

    def remove_user_web_subscriptions
      change { (Web::PushSubscription.for_user(user.id) | access_token.web_push_subscriptions).size }.to(0)
    end

    def stub_redis
      allow(redis)
        .to receive(:pipelined)
        .and_yield(redis_pipeline_stub)
    end
  end

  describe '#mark_email_as_confirmed!' do
    subject { user.mark_email_as_confirmed! }

    let!(:user) { Fabricate(:user, confirmed_at: confirmed_at) }

    context 'when user is new' do
      let(:confirmed_at) { nil }

      it 'confirms user and delivers welcome email', :inline_jobs do
        emails = capture_emails { subject }

        expect(user.confirmed_at).to be_present
        expect(emails.size)
          .to eq(1)
        expect(emails.first)
          .to have_attributes(
            to: contain_exactly(user.email),
            subject: eq(I18n.t('user_mailer.welcome.subject'))
          )
      end
    end

    context 'when user is not new' do
      let(:confirmed_at) { Time.zone.now }

      it 'confirms user but does not deliver welcome email' do
        emails = capture_emails { subject }

        expect(user.confirmed_at).to be_present
        expect(emails).to be_empty
      end
    end
  end

  describe '#active_for_authentication?' do
    subject { user.active_for_authentication? }

    let(:user) { Fabricate(:user, disabled: disabled, confirmed_at: confirmed_at) }

    context 'when user is disabled' do
      let(:disabled) { true }

      context 'when user is confirmed' do
        let(:confirmed_at) { Time.zone.now }

        it { is_expected.to be true }
      end

      context 'when user is not confirmed' do
        let(:confirmed_at) { nil }

        it { is_expected.to be true }
      end
    end

    context 'when user is not disabled' do
      let(:disabled) { false }

      context 'when user is confirmed' do
        let(:confirmed_at) { Time.zone.now }

        it { is_expected.to be true }
      end

      context 'when user is not confirmed' do
        let(:confirmed_at) { nil }

        it { is_expected.to be true }
      end
    end
  end

  describe 'staff notification recipients' do
    it 'walks only authorized recipients without loading users or unrequested accounts' do
      stub_const('User::READ_BATCH_SIZE', 1)
      first = Fabricate(:admin_user)
      Fabricate(:user)
      last = Fabricate(:owner_user)
      first.update!(settings_attributes: { 'notification_emails.pending_account' => false })
      last.update!(settings_attributes: { 'notification_emails.pending_account' => true })
      ids = [first.account_id, last.account_id]
      expect(User).not_to receive(:instantiate)
      expect(Account).not_to receive(:instantiate)

      expect(StaffNotifications.enum_for(:each_account_id, :manage_users).to_a).to eq(ids)
      expect(StaffNotifications.enum_for(:each_subscriber_id, :manage_users, 'notification_emails.pending_account').to_a).to eq([last.account_id])
      expect(StaffNotifications.enum_for(:each_recipient, :manage_users).map(&:account_id)).to eq(ids)
    end
  end

  describe '.each_with_permissions' do
    before { Fabricate(:moderator_user) }

    context 'when there are not any user roles' do
      before { UserRole.all.each(&:destroy) }

      it 'returns an empty list' do
        expect(described_class.each_with_permissions(:manage_blocks).to_a).to eq([])
      end
    end

    context 'when there are not users with the needed role' do
      it 'returns an empty list' do
        expect(described_class.each_with_permissions(:manage_blocks).to_a).to eq([])
      end
    end

    context 'when there are users with roles' do
      let!(:admin_user) { Fabricate(:admin_user) }

      it 'returns the users with the role' do
        expect(described_class.each_with_permissions(:manage_blocks).to_a).to eq([admin_user])
      end

      it 'preloads the accounts on every batch without reading unrelated users' do
        stub_const('User::READ_BATCH_SIZE', 1)
        owner = Fabricate(:owner_user)
        Fabricate(:user)

        results = described_class.each_with_permissions(:manage_blocks, with_accounts: true).to_a

        expect(results).to eq([admin_user, owner])
        expect(results).to all(be_preloaded(:account))
        expect(results.map(&:account)).to eq([admin_user.account, owner.account])
      end
    end
  end

  describe 'pending registration queue' do
    it 'orders the limited review page by age and the full scan by ID', :aggregate_failures do
      queue = UserRegistration::ReviewQueue
      stub_const('UserRegistration::ReviewQueue::BATCH_SIZE', 1)
      first = Fabricate(:user, created_at: 1.day.ago)
      oldest = Fabricate(:user, created_at: 2.days.ago)
      tied = Fabricate(:user, created_at: oldest.created_at)
      Fabricate(:user, created_at: 3.days.ago)
      [first, oldest, tied].each { |user| user.update_column(:approved, false) }

      expect(queue.oldest_pending(limit: 2)).to eq([oldest, tied])
      expect(queue.each_pending.to_a).to eq([first, oldest, tied])
    end

    it 'yields only pending registrations past the cursor without a sent confirmation, in ID order' do
      stub_const('UserRegistration::ReviewQueue::BATCH_SIZE', 1)
      previous, first, mailed, approved, last = Fabricate.times(5, :user)
      [previous, first, mailed, last].each { |user| user.update_column(:approved, false) }
      mailed.update_column(:confirmation_sent_at, Time.current)
      expect(approved).to be_approved

      notices = UserRegistration::ReviewQueue.each_notice(after_id: previous.id)

      expect(notices.map(&:account_id)).to eq([first.account_id, last.account_id])
    end
  end

  describe 'explicit role assignment counts' do
    it 'counts explicitly assigned users, not users who fall back to Everyone' do
      role = Fabricate(:user_role)
      everyone = UserRole.everyone
      Fabricate(:user, role: role)
      Fabricate(:user, role: role)
      Fabricate(:user, role: nil)

      expect(UserRoleAssignments::Counts.for_roles([role.id, everyone.id])).to eq(role.id => 2)
    end
  end

  describe 'OAuth application last used dates' do
    let!(:user) { Fabricate(:user) }

    let!(:never_used_application) { Fabricate :application, owner: user }
    let!(:application_one) { Fabricate :application, owner: user }
    let!(:application_two) { Fabricate :application, owner: user }

    before do
      _other_user_token = Fabricate :access_token, last_used_at: 3.days.ago
      _never_used_token = Fabricate :access_token, application: never_used_application, resource_owner_id: user.id, last_used_at: nil
      _app_one_old_token = Fabricate :access_token, application: application_one, resource_owner_id: user.id, last_used_at: 5.days.ago
      _app_one_new_token = Fabricate :access_token, application: application_one, resource_owner_id: user.id, last_used_at: 1.day.ago
      _never_used_token = Fabricate :access_token, application: application_two, resource_owner_id: user.id, last_used_at: 5.days.ago
    end

    it 'returns a hash of unique applications with last used values' do
      expect(Doorkeeper::AccessToken.last_used_by_application(user.id))
        .to include(application_one.id => be_within(1.0).of(1.day.ago))
        .and include(application_two.id => be_within(1.0).of(5.days.ago))
        .and not_include(never_used_application.id)
    end
  end

  describe 'security key enrollment' do
    it 'creates the recovery codes once for multiple keys', :aggregate_failures do
      user = Fabricate(:user, otp_backup_codes: nil)
      user.preload_security_keys([])
      keys = %w(Primary Spare).map { |nickname| Fabricate.build(:webauthn_credential, user_id: user.id, nickname:) }

      first = UserSecurity::SecurityKeys.enroll(user, **keys.first.attributes.symbolize_keys.slice(:external_id, :public_key, :nickname, :sign_count))
      expect(user.registered_security_keys).to eq([first.credential])
      stored_codes = user.reload.otp_backup_codes
      second = UserSecurity::SecurityKeys.enroll(user, **keys.last.attributes.symbolize_keys.slice(:external_id, :public_key, :nickname, :sign_count))

      expect(first.first_key).to be true
      expect(first.recovery_codes).to be_present
      expect(second.first_key).to be false
      expect(second.recovery_codes).to be_nil
      expect(user.reload.otp_backup_codes).to eq(stored_codes)
    end
  end

  describe 'rotating recovery codes' do
    it 'replaces only the hashes and does not save pending changes on the caller', :aggregate_failures do
      user = Fabricate(:user, otp_required_for_login: true, otp_secret: User.generate_otp_secret)
      old_codes = user.generate_otp_backup_codes!
      user.save!
      stale = described_class.find(user.id)
      stale.locale = 'fr'
      new_secret = User.generate_otp_secret
      user.update!(otp_secret: new_secret, locale: 'de')

      codes = UserSecurity::RecoveryCodes.rotate!(stale)

      expect(user.reload).to have_attributes(otp_secret: new_secret, locale: 'de')
      expect(stale.locale_changed?).to be true
      expect(stale.otp_backup_codes).to eq(user.otp_backup_codes)
      expect(user.invalidate_otp_backup_code!(old_codes.first)).to be false
      expect(user.invalidate_otp_backup_code!(codes.first)).to be true
    end
  end

  describe 'security key removal' do
    it 'does not remove a key belonging to a different owner', :aggregate_failures do
      user = Fabricate(:user)
      own = Fabricate(:webauthn_credential, user_id: user.id)
      foreign = Fabricate(:webauthn_credential)

      expect(UserSecurity::SecurityKeys.remove(user, foreign.id)).to be_nil
      expect(user.registered_security_keys).to eq([own])
      expect(WebauthnCredential.find(foreign.id)).to eq(foreign)
    end
  end

  describe 'disabling account security keys' do
    it 'clears the latest credentials and OTP state even when the caller was hydrated earlier', :aggregate_failures do
      user = Fabricate(:user)
      stale = described_class.find(user.id)
      user.update!(otp_required_for_login: true, otp_secret: User.generate_otp_secret, otp_backup_codes: %w(backup))
      Fabricate(:webauthn_credential, user_id: user.id)

      UserSecurity::TwoFactorSettings.disable_all!(stale)

      expect(stale).to have_attributes(otp_enabled?: false, otp_secret: nil, otp_backup_codes: [])
      expect(user.reload).to have_attributes(otp_enabled?: false, otp_secret: nil, otp_backup_codes: [])
      expect(user.registered_security_keys).to be_empty
    end
  end

  describe 'standalone two-factor persistence', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    let(:owner) { Fabricate(:user, otp_required_for_login: true, otp_secret: described_class.generate_otp_secret) }

    it 'rolls back enrollment when the recovery code write does not complete', :aggregate_failures do
      key = Fabricate.build(:webauthn_credential, user_id: owner.id)
      allow(UserPersistence::Queries::Update).to receive(:call).and_wrap_original do |query, database, **binds|
        query.call(database, **binds)
        raise IOError, 'recovery code write interrupted'
      end

      expect do
        with_standalone_writer do
          UserSecurity::SecurityKeys.enroll(owner, **key.attributes.symbolize_keys.slice(:external_id, :public_key, :nickname, :sign_count))
        end
      end.to raise_error(IOError, 'recovery code write interrupted')
      expect(owner.reload.registered_security_keys).to be_empty
      expect(owner.otp_backup_codes).to be_blank
    end

    it 'restores the last key and recovery codes if clearing them does not complete', :aggregate_failures do
      owner.update!(otp_required_for_login: false, otp_backup_codes: %w(backup))
      key = Fabricate(:webauthn_credential, user_id: owner.id)
      allow(UserPersistence::Queries::Update).to receive(:call).and_wrap_original do |query, database, **binds|
        query.call(database, **binds)
        raise IOError, 'two-factor update interrupted'
      end

      expect do
        with_standalone_writer { UserSecurity::SecurityKeys.remove(owner, key.id) }
      end.to raise_error(IOError, 'two-factor update interrupted')
      expect(owner.reload).to have_attributes(otp_backup_codes: %w(backup), registered_security_keys: [key])
    end

    it 'does not consume the setup proof if saving the OTP enrollment fails', :aggregate_failures do
      freeze_time do
        user = Fabricate(:user)
        secret = described_class.generate_otp_secret
        code = ROTP::TOTP.new(secret).now
        allow(UserPersistence::Queries::Update).to receive(:call).and_wrap_original do |query, database, **binds|
          query.call(database, **binds)
          raise IOError, 'OTP enrollment interrupted'
        end

        expect do
          with_standalone_writer { UserSecurity::OtpEnrollment.confirm(user, code, secret:) }
        end.to raise_error(IOError, 'OTP enrollment interrupted')
        expect(user.reload).to have_attributes(otp_enabled?: false, consumed_timestep: nil, otp_secret: nil)

        allow(UserPersistence::Queries::Update).to receive(:call).and_call_original
        with_standalone_writer { expect(UserSecurity::OtpEnrollment.confirm(user, code, secret:)).to be_present }
        expect(user.reload).to have_attributes(otp_enabled?: true, consumed_timestep: be_present, otp_secret: secret)
      end
    end

    it 'rejects a stale OTP setup even if the newer credential has the same timestamp', :aggregate_failures do
      stale = described_class.find(owner.id)
      setup_secret = described_class.generate_otp_secret
      active_secret = described_class.generate_otp_secret
      with_standalone_writer do
        owner.update_column(:otp_secret, active_secret)
        expect(owner.reload.updated_at).to eq(stale.updated_at)

        result = UserSecurity::OtpEnrollment.confirm(stale, ROTP::TOTP.new(setup_secret).now, secret: setup_secret)
        expect(result).to be_nil
      end
      expect(owner.reload).to have_attributes(otp_secret: active_secret, consumed_timestep: nil)
    end

    it 'changes a single user preference without changing stored two-factor material', :aggregate_failures do
      secret = owner.otp_secret
      user = described_class.find(owner.id)

      with_standalone_writer do
        expect(user.update_column(:locale, 'fr')).to be true
        expect(user.reload).to be_otp_required_for_login
        expect(user.otp_secret).to eq(secret)
      end
      expect(owner.reload.locale).to eq('fr')
    end

    it 'records activity using the allowed lock and scoped user write', :aggregate_failures do
      stale = described_class.find(owner.id)
      with_standalone_writer do
        UserSecurity::SignInActivity.record(owner, new_sign_in: true)
        UserSecurity::SignInActivity.record(stale, new_sign_in: true)
      end

      expect(owner.reload.sign_in_count).to eq(2)
      expect(owner.otp_secret).to eq(stale.otp_secret)
    end

    it 'consumes a timestep once, even when two readers loaded it before the first write' do
      freeze_time do
        code = owner.current_otp
        other = described_class.find(owner.id)

        with_standalone_writer do
          expect(owner.validate_and_consume_otp!(code)).to be(true)
          expect(other.validate_and_consume_otp!(code)).to be(false)
        end
        expect(other.reload.consumed_timestep).to eq(owner.consumed_timestep)
      end
    end

    it 'rejects an old OTP proof after the secret changes without relying on a timestamp change', :aggregate_failures do
      freeze_time do
        stale = described_class.find(owner.id)
        old_code = stale.current_otp
        updated_at = stale.updated_at

        with_standalone_writer do
          expect(owner.update_column(:otp_secret, described_class.generate_otp_secret)).to be true
          expect(owner.reload.updated_at).to eq(updated_at)
          expect(stale.validate_and_consume_otp!(old_code)).to be false
          expect(owner.validate_and_consume_otp!(owner.current_otp)).to be true
        end
      end
    end

    it 'removes only the redeemed backup code, including when an old copy is presented' do
      codes = owner.generate_otp_backup_codes!
      owner.save!
      other = described_class.find(owner.id)

      with_standalone_writer do
        expect(owner.invalidate_otp_backup_code!(codes.first)).to be(true)
        expect(other.invalidate_otp_backup_code!(codes.first)).to be(false)
        expect(other.reload.invalidate_otp_backup_code!(codes.last)).to be(true)
      end
      expect(owner.reload.otp_backup_codes.size).to eq(codes.size - 2)
    end
  end
end
