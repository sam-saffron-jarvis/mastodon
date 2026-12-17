# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Account do
  it_behaves_like 'Reviewable'

  it 'persists profile fields as JSON arrays accessible to SQL on insert and update', :aggregate_failures do
    account = Fabricate(:account, fields: [{ name: 'Mood', value: 'Happy' }])
    read = lambda do
      ApplicationRecord.with_connection do |connection|
        connection.raw_connection.exec_params("SELECT jsonb_typeof(fields), fields #>> '{0,value}' FROM accounts WHERE id = $1", [account.id]).values.first
      end
    end

    expect(read.call).to eq(%w(array Happy))
    account.update!(fields: [{ name: 'Mood', value: 'Excited' }])
    expect(read.call).to eq(%w(array Excited))
    expect(account.reload.fields.first.value).to eq('Excited')
  end

  it 'keeps in-place profile field edits pending across a partial update', :aggregate_failures do
    account = Fabricate(:account, fields: [{ name: 'Mood', value: 'Happy' }]).reload
    account[:fields].first['value'] = 'Excited'

    allow(AccountPersistence::Queries::Update).to receive(:call).and_call_original
    events = capture_notifications('sql.qsql') do
      expect(account.will_save_change_to_fields?).to be true
      expect(account.update_column(:display_name, 'New display name')).to be true
    end
    expect(events.map { |event| event.payload[:label] }).to eq(['AccountPersistence::Queries::Update'])
    expect(AccountPersistence::Queries::Update).to have_received(:call).with(anything, hash_including(changed: ['display_name'], fields: nil, display_name: 'New display name'))
    expect(account.saved_change_to_fields?).to be false
    expect(account.will_save_change_to_fields?).to be true
    expect(described_class.find(account.id).fields.first.value).to eq('Happy')

    described_class.find(account.id).update_column(:note, 'Edited separately')
    account.save!

    expect(account.saved_change_to_fields?).to be true
    expect(account.will_save_change_to_fields?).to be false
    expect(account.reload).to have_attributes(note: 'Edited separately', display_name: 'New display name')
    expect(account.fields.first.value).to eq('Excited')
  end

  it 'cannot change an existing account primary key through a profile save' do
    account = Fabricate(:account)
    id = account.id
    account.id = id + 1
    account.note = 'Do not apply this edit'

    expect { account.save! }.to raise_error(ArgumentError, 'cannot change the ID of a persisted account')
    expect(described_class.find(id).note).not_to eq('Do not apply this edit')
  end

  it 'validates direct update columns before assigning any selected fields' do
    account = Fabricate(:account)

    expect { account.update_columns(note: 'Do not assign', created_at: Time.current) }
      .to raise_error(ArgumentError, 'unsupported account column')
    expect(account.will_save_change_to_note?).to be false
  end

  it 'hydrates stored attributes without importing private keys or search metadata', :aggregate_failures do
    account = described_class.instantiate(id: 17, 'username' => 'alice', private_key: 'legacy private key', rank: 1)

    expect(account).to be_persisted
    expect(account).not_to be_changed
    expect(account.username).to eq('alice')
    expect(account.has_attribute?(:rank)).to be false
    expect(account.attributes).not_to include('private_key', 'rank')
  end

  it 'hydrates existing references once, but keeps find strict about missing rows', :aggregate_failures do
    account = Fabricate(:account)
    missing = 9_223_372_036_854_775_807

    expect(described_class.by_ids([account.id.to_s, nil, account.id, missing])).to eq([account])
    expect(described_class.by_ids([])).to eq([])
    expect { described_class.find([account.id, missing]) }.to raise_error(Mastodon::Persistence::RecordNotFound)
  end

  describe 'standalone profile persistence', :clean_committed_records, use_transactional_tests: false do
    include_context 'with the standalone writer'

    it 'clears a selected nullable field without replacing other profile data', :aggregate_failures do
      account = Fabricate(:account, discoverable: true, fields: [{ name: 'Mood', value: 'Happy' }])

      with_standalone_writer do
        expect(account.update_column(:discoverable, nil)).to be true
      end

      expect(account.reload.discoverable).to be_nil
      expect(account.fields.first.value).to eq('Happy')
    end
  end

  describe 'local actor provisioning' do
    before { Setting.authorized_fetch = true }

    it 'keeps an assigned signing key and installs the staged reach filter' do
      account = Fabricate.build(:account)
      filter = account.build_reach_filter
      filter.add('old.example')
      allow(AccountReachFilter).to receive(:provision_for_signed_fetch!).and_call_original

      account.save!

      expect(AccountReachFilter).not_to have_received(:provision_for_signed_fetch!).with(account.id)
      expect(account.reload.keypairs.size).to eq(1)
      expect(account.reach_filter.filter_inboxes(%w(https://old.example/inbox https://other.example/inbox)))
        .to eq(['https://old.example/inbox'])
    end

    it 'does not provision a local signing key or a reach filter for a remote actor' do
      account = Fabricate(:remote_account, keypairs: [])

      expect(account.reload.keypairs).to be_empty
      expect(account.reach_filter).to be_nil
    end
  end

  describe 'account relationships' do
    let(:owner) { Fabricate(:account) }
    let(:other) { Fabricate(:account) }

    it 'continues with subsequent dependencies after logging a cleanup failure' do
      FollowRecommendationSuppression.create!(account: owner)
      survivor = FollowRecommendationSuppression.create!(account: other)
      allow(AccountDeletionRequest).to receive(:delete_for_account).with(owner.id).and_raise('cleanup interrupted')
      allow(Rails.logger).to receive(:warn).and_call_original
      allow(FollowRecommendationSuppression).to receive(:remove_for_accounts).and_call_original

      expect(AccountLifecycle::Remove.call(owner)).to eq(owner)

      expect(Rails.logger).to have_received(:warn).with(/account dependent cleanup AccountDeletionRequest failed: RuntimeError: cleanup interrupted/)
      expect(FollowRecommendationSuppression).to have_received(:remove_for_accounts).with([owner.id])
      expect(owner).to be_destroyed
      expect(described_class.find_by(id: owner.id)).to be_nil
      expect(other.follow_recommendation_suppression).to eq(survivor)
    end

    it 'does not delete the account or emit removal effects after required cleanup fails' do
      allow(Lists::List).to receive(:owned_ids).with(owner.id).and_raise('list cleanup interrupted')
      allow(AccountLifecycle::Discoverability).to receive(:after_commit).and_call_original

      expect { AccountLifecycle::Remove.call(owner) }.to raise_error('list cleanup interrupted')

      expect(described_class.find(owner.id)).to eq(owner)
      expect(owner).not_to be_destroyed
      expect(AccountLifecycle::Discoverability).not_to have_received(:after_commit).with(owner, :destroy)
    end

    it 'leaves passive links intact until physical deletion, including when the final delete fails' do
      third = Fabricate(:account)
      [[owner, other], [other, owner], [other, third]].each do |author, target|
        Fabricate(:account_note, account: author, target_account: target)
        Fabricate(:account_pin, account: author, target_account: target)
        Fabricate(:account_moderation_note, account: author, target_account: target)
      end
      Fabricate(:account_domain_block, account: owner, domain: 'blocked.example')
      Fabricate(:account_statuses_cleanup_policy, account: owner)
      Fabricate(:status_pin, account: owner, status: Fabricate(:status, account: owner))
      migration = Fabricate(:account_migration, account: owner)
      allow(AccountQueries::Delete).to receive(:call).and_raise('account delete failed')

      expect { owner.destroy! }.to raise_error('account delete failed')
      expect(AccountNote.find_pair(other.id, owner.id)).to be_present
      # Unlike notes, endorsements must disappear with the earlier unfollow.
      expect(AccountPin.find_pair(owner.id, other.id)).to be_nil
      expect(AccountPin.find_pair(other.id, owner.id)).to be_nil
      expect(AccountModerationNote.about_account(owner.id)).not_to be_empty
      expect(AccountDomainBlock.blocked_exact?(owner.id, 'blocked.example')).to be(true)
      expect(AccountStatusesCleanupPolicy.for_account(owner.id)).to be_present
      expect(StatusPins.count_for_account(owner.id)).to eq(1)
      expect(AccountMigration.find(migration.id)).to be_present

      allow(AccountQueries::Delete).to receive(:call).and_call_original
      owner.destroy!
      expect(AccountDomainBlock.blocked_exact?(owner.id, 'blocked.example')).to be(false)
      expect(AccountStatusesCleanupPolicy.for_account(owner.id)).to be_nil
      expect(StatusPins.count_for_account(owner.id)).to eq(0)
      expect { AccountMigration.find(migration.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      [[owner, other], [other, owner]].each do |author, target|
        expect(AccountNote.find_pair(author.id, target.id)).to be_nil
        expect(AccountPin.find_pair(author.id, target.id)).to be_nil
        expect(AccountModerationNote.about_account(target.id)).to be_empty
      end
      expect(AccountNote.find_pair(other.id, third.id)).to be_present
      expect(AccountPin.find_pair(other.id, third.id)).to be_present
      expect(AccountModerationNote.about_account(third.id).size).to eq(1)
    end

    it 'cascades notification policies only for the deleted account', :aggregate_failures do
      NotificationPolicy.create!(account_id: owner.id)
      survivor = NotificationPolicy.create!(account_id: other.id)

      owner.destroy!

      expect(NotificationPolicy.find_by(account_id: owner.id)).to be_nil
      expect(NotificationPolicy.find_by(account_id: other.id).id).to eq(survivor.id)
    end

    it 'scopes private notes by author and target independently', :aggregate_failures do
      note = Fabricate(:account_note, account: owner, target_account: other)
      Fabricate(:account_note, account: other, target_account: owner)
      found = AccountNote.find_pair(owner.id, other.id)
      expect(found.id).to eq(note.id)
      expect(found.account).to eq(owner)
      expect(found.target_account).to eq(other)
    end

    it 'deletes only the action logs of the specified actor', :aggregate_failures do
      log = Fabricate(:action_log, account: owner, target: other)
      survivor = Fabricate(:action_log, account: other, target: owner)
      expect(Admin::ActionLog.find(log.id).account).to eq(owner)
      Admin::ActionLog.delete_for_account(owner.id)
      expect { Admin::ActionLog.find(log.id) }.to raise_error(Mastodon::Persistence::RecordNotFound)
      expect(Admin::ActionLog.find(survivor.id).account).to eq(other)
    end

    it 'finds notes targeting the account regardless of who wrote them', :aggregate_failures do
      third = Fabricate(:account)
      Fabricate(:account_note, account: other, target_account: owner)
      Fabricate(:account_note, account: third, target_account: owner)
      Fabricate(:account_note, account: owner, target_account: other)
      notes = []
      AccountNote.each_targeted_note(owner.id) { |note, _locale| notes << note }
      expect(notes.map(&:account)).to contain_exactly(other, third)
      expect(notes.map(&:target_account)).to all(eq(owner))
    end
  end

  context 'with an account record' do
    subject { Fabricate(:account) }

    let(:bob) { Fabricate(:account, username: 'bob') }

    describe '#follow!' do
      it 'creates a follow' do
        follow = subject.follow!(bob)

        expect(follow).to be_instance_of Follow
        expect(follow.account).to eq subject
        expect(follow.target_account).to eq bob
      end
    end

    describe '#unfollow!' do
      before do
        subject.follow!(bob)
      end

      it 'destroys a follow' do
        unfollow = subject.unfollow!(bob)

        expect(unfollow).to be_instance_of Follow
        expect(unfollow.account).to eq subject
        expect(unfollow.target_account).to eq bob
        expect(unfollow.destroyed?).to be true
      end
    end

    describe '#following?' do
      it 'returns true when the target is followed' do
        subject.follow!(bob)
        expect(subject.following?(bob)).to be true
      end

      it 'returns false if the target is not followed' do
        expect(subject.following?(bob)).to be false
      end
    end
  end

  describe '#local?' do
    context 'when the domain is null' do
      subject { Fabricate.build :account, domain: nil }

      it { is_expected.to be_local }
    end

    context 'when the domain is present' do
      subject { Fabricate.build :account, domain: 'host.example' }

      it { is_expected.to_not be_local }
    end
  end

  describe '#remote?' do
    context 'when the domain is null' do
      subject { Fabricate.build :account, domain: nil }

      it { is_expected.to_not be_remote }
    end

    context 'when the domain is present' do
      subject { Fabricate.build :account, domain: 'host.example' }

      it { is_expected.to be_remote }
    end
  end

  describe '#actor_type_application?' do
    context 'when the actor is not of type application' do
      subject { Fabricate.build :account, actor_type: 'Person' }

      it { is_expected.to_not be_actor_type_application }
    end

    context 'when the actor is of type application' do
      subject { Fabricate.build :account, actor_type: 'Application' }

      it { is_expected.to be_actor_type_application }
    end
  end

  describe 'Local domain user methods' do
    subject { Fabricate(:account, domain: nil, username: 'alice') }

    around do |example|
      before = Rails.configuration.x.local_domain
      example.run
      Rails.configuration.x.local_domain = before
    end

    describe '#to_webfinger_s' do
      it 'returns a webfinger string for the account' do
        Rails.configuration.x.local_domain = 'example.com'

        expect(subject.to_webfinger_s).to eq 'acct:alice@example.com'
      end
    end

    describe '#local_username_and_domain' do
      it 'returns the username and local domain for the account' do
        Rails.configuration.x.local_domain = 'example.com'

        expect(subject.local_username_and_domain).to eq 'alice@example.com'
      end
    end
  end

  describe '#acct' do
    it 'returns username for local users' do
      account = Fabricate(:account, domain: nil, username: 'alice')
      expect(account.acct).to eql 'alice'
    end

    it 'returns username@domain for foreign users' do
      account = Fabricate(:account, domain: 'foreign.tld', username: 'alice')
      expect(account.acct).to eql 'alice@foreign.tld'
    end
  end

  describe 'AccountProfiles::Media.save_with_optional_media!' do
    before do
      stub_request(:get, 'https://remote.test/valid_avatar').to_return(request_fixture('avatar.txt'))
      stub_request(:get, 'https://remote.test/invalid_avatar').to_return(request_fixture('feed.txt'))
    end

    let(:account) do
      Fabricate(:account,
                avatar_remote_url: 'https://remote.test/valid_avatar',
                header_remote_url: 'https://remote.test/valid_avatar')
    end

    let!(:expectation) { account.dup }

    context 'with valid properties' do
      before do
        AccountProfiles::Media.save_with_optional_media!(account)
      end

      it 'unchanges avatar, header, avatar_remote_url, and header_remote_url' do
        expect(account.avatar_remote_url).to eq expectation.avatar_remote_url
        expect(account.header_remote_url).to eq expectation.header_remote_url
        expect(account.avatar_file_name).to  eq expectation.avatar_file_name
        expect(account.header_file_name).to  eq expectation.header_file_name
      end
    end

    context 'with invalid properties' do
      before do
        account.avatar_remote_url = 'https://remote.test/invalid_avatar'
        AccountProfiles::Media.save_with_optional_media!(account)
      end

      it 'sets default avatar, header, avatar_remote_url, and header_remote_url' do
        expect(account.avatar_remote_url).to eq 'https://remote.test/invalid_avatar'
        expect(account.header_remote_url).to eq expectation.header_remote_url
        expect(account.avatar_file_name).to  be_nil
        expect(account.header_file_name).to  eq expectation.header_file_name
      end
    end
  end

  describe 'AccountRefresh.stale?' do
    let(:account) { Fabricate(:account, last_webfingered_at: last_webfingered_at) }

    context 'when last_webfingered_at is nil' do
      let(:last_webfingered_at) { nil }

      it 'returns true' do
        expect(AccountRefresh.stale?(account)).to be true
      end
    end

    context 'when last_webfingered_at is before the threshold' do
      let(:last_webfingered_at) { (AccountRefresh::STALE_THRESHOLD + 1.hour).ago }

      it 'returns true' do
        expect(AccountRefresh.stale?(account)).to be true
      end
    end

    context 'when last_webfingered_at is after the threshold' do
      let(:last_webfingered_at) { (AccountRefresh::STALE_THRESHOLD - 1.hour).ago }

      it 'returns false' do
        expect(AccountRefresh.stale?(account)).to be false
      end
    end

    it 'treats a recently checked invalidated handle as stale' do
      account = Fabricate(:remote_account, last_webfingered_at: Time.current)
      account.invalidate_username!

      expect(AccountRefresh.stale?(account)).to be true
    end
  end

  describe 'AccountRefresh.refresh_profile' do
    let(:account) { Fabricate(:account, domain: domain) }
    let(:acct)    { account.acct }

    context 'when domain is nil' do
      let(:domain) { nil }

      it 'returns nil' do
        expect(AccountRefresh.refresh_profile(account)).to be_nil
      end

      it 'does not call ResolveAccountService#call' do
        service = instance_double(ResolveAccountService, call: nil)
        allow(ResolveAccountService).to receive(:new).and_return(service)

        AccountRefresh.refresh_profile(account)

        expect(service).to_not have_received(:call).with(acct)
      end
    end

    context 'when domain is present' do
      let(:domain) { 'example.com' }

      it 'calls ResolveAccountService#call' do
        service = instance_double(ResolveAccountService, call: nil)
        allow(ResolveAccountService).to receive(:new).and_return(service)

        AccountRefresh.refresh_profile(account)

        expect(service).to have_received(:call).with(acct).once
      end
    end
  end

  describe '#to_param' do
    it 'returns username' do
      account = Fabricate(:account, username: 'alice')
      expect(account.to_param).to eq 'alice'
    end
  end

  describe '#keypair' do
    it 'returns a Keypair object with a RSA key pair' do
      account = Fabricate(:account)
      expect(account.keypair).to be_instance_of Keypair
      expect(account.keypair.keypair).to be_instance_of OpenSSL::PKey::RSA
    end
  end

  describe '#object_type' do
    it 'is always a person' do
      account = Fabricate(:account)
      expect(account.object_type).to be :person
    end
  end

  describe '#favourited?' do
    subject { Fabricate(:account) }

    let(:original_status) do
      author = Fabricate(:account, username: 'original')
      Fabricate(:status, account: author)
    end

    context 'when the status is a reblog of another status' do
      let(:original_reblog) do
        author = Fabricate(:account, username: 'original_reblogger')
        Fabricate(:status, reblog: original_status, account: author)
      end

      it 'is true when this account has favourited it' do
        Fabricate(:favourite, status: original_reblog, account: subject)

        expect(subject.favourited?(original_status)).to be true
      end

      it 'is false when this account has not favourited it' do
        expect(subject.favourited?(original_status)).to be false
      end
    end

    context 'when the status is an original status' do
      it 'is true when this account has favourited it' do
        Fabricate(:favourite, status: original_status, account: subject)

        expect(subject.favourited?(original_status)).to be true
      end

      it 'is false when this account has not favourited it' do
        expect(subject.favourited?(original_status)).to be false
      end
    end
  end

  describe '#reblogged?' do
    subject { Fabricate(:account) }

    let(:original_status) do
      author = Fabricate(:account, username: 'original')
      Fabricate(:status, account: author)
    end

    context 'when the status is a reblog of another status' do
      let(:original_reblog) do
        author = Fabricate(:account, username: 'original_reblogger')
        Fabricate(:status, reblog: original_status, account: author)
      end

      it 'is true when this account has reblogged it' do
        Fabricate(:status, reblog: original_reblog, account: subject)

        expect(subject.reblogged?(original_reblog)).to be true
      end

      it 'is false when this account has not reblogged it' do
        expect(subject.reblogged?(original_reblog)).to be false
      end
    end

    context 'when the status is an original status' do
      it 'is true when this account has reblogged it' do
        Fabricate(:status, reblog: original_status, account: subject)

        expect(subject.reblogged?(original_status)).to be true
      end

      it 'is false when this account has not reblogged it' do
        expect(subject.reblogged?(original_status)).to be false
      end
    end
  end

  describe '#excluded_from_timeline_account_ids' do
    it 'includes account ids of blockings, blocked_bys and mutes' do
      account = Fabricate(:account)
      block = Fabricate(:block, account: account)
      mute = Fabricate(:mute, account: account)
      block_by = Fabricate(:block, target_account: account)

      results = account.excluded_from_timeline_account_ids
      expect(results.size).to eq 3
      expect(results).to include(
        block.target_account.id,
        mute.target_account.id,
        block_by.account.id
      )
    end
  end

  describe '#excluded_from_timeline_domains' do
    it 'returns the domains blocked by the account' do
      account = Fabricate(:account)
      account.block_domain!('domain')
      expect(account.excluded_from_timeline_domains).to contain_exactly('domain')
    end
  end

  describe '#statuses_count' do
    subject { Fabricate(:account) }

    it 'counts statuses' do
      Fabricate(:status, account: subject)
      Fabricate(:status, account: subject)
      expect(subject.statuses_count).to eq 2
    end

    it 'does not count direct statuses' do
      Fabricate(:status, account: subject, visibility: :direct)
      expect(subject.statuses_count).to eq 0
    end

    it 'is decremented when status is removed' do
      status = Fabricate(:status, account: subject)
      expect(subject.statuses_count).to eq 1
      status.destroy
      expect(subject.statuses_count).to eq 0
    end

    it 'is decremented when status is removed when account is not preloaded' do
      status = Fabricate(:status, account: subject)
      expect(subject.reload.statuses_count).to eq 1
      clean_status = Status.find(status.id)
      expect(clean_status.instance_variable_defined?(:@account)).to be(false)
      clean_status.destroy
      expect(subject.reload.statuses_count).to eq 0
    end
  end

  describe 'MENTION_RE' do
    subject { described_class::MENTION_RE }

    it 'matches usernames in the middle of a sentence' do
      expect(subject.match('Hello to @alice from me')[1]).to eq 'alice'
    end

    it 'matches usernames in the beginning of status' do
      expect(subject.match('@alice Hey how are you?')[1]).to eq 'alice'
    end

    it 'matches full usernames' do
      expect(subject.match('@alice@example.com')[1]).to eq 'alice@example.com'
    end

    it 'matches full usernames with a dot at the end' do
      expect(subject.match('Hello @alice@example.com.')[1]).to eq 'alice@example.com'
    end

    it 'matches dot-prepended usernames' do
      expect(subject.match('.@alice I want everybody to see this')[1]).to eq 'alice'
    end

    it 'does not match e-mails' do
      expect(subject.match('Drop me an e-mail at alice@example.com')).to be_nil
    end

    it 'does not match URLs' do
      expect(subject.match('Check this out https://medium.com/@alice/some-article#.abcdef123')).to be_nil
    end

    it 'does not match URL query string' do
      expect(subject.match('https://example.com/?x=@alice')).to be_nil
    end

    it 'matches usernames immediately following the letter ß' do
      expect(subject.match('Hello toß @alice from me')[1]).to eq 'alice'
    end

    it 'matches usernames containing uppercase characters' do
      expect(subject.match('Hello to @aLice@Example.com from me')[1]).to eq 'aLice@Example.com'
    end

    it 'matches usernames ascii mention' do
      expect(subject.match('hi @bob@example.com here')[1]).to eq 'bob@example.com'
    end

    it 'matches with trailing punctuation' do
      expect(subject.match('greet @arnt@grå.org, then go')[1]).to eq 'arnt@grå.org'
    end

    it 'matches implausible host' do
      expect(subject.match('hi @arnt@nope not')[1]).to eq 'arnt@nope'
    end

    it 'does not match after a slash (inside a URL path)' do
      expect(subject.match('hi https://example.com/@arnt@grå.org')).to be_nil
    end

    it 'matches username with IDN domain name' do
      expect(subject.match('hi @arnt@grå.org')[1]).to eq 'arnt@grå.org'
    end

    it 'does not match after a word character' do
      expect(subject.match('hi foo@arnt@grå.org')).to be_nil
    end

    it 'matches a local @user (no host)' do
      expect(subject.match('@bob says hi')[1]).to eq 'bob'
    end

    it 'finds first mention, with two mentions in one string' do
      expect(subject.match('@arnt@grå.org and @bob@example.com')[1]).to eq 'arnt@grå.org'
    end

    it 'matches a CJK-IDN mention' do
      expect(subject.match('hi @user@慕田峪长城.网址 today')[1]).to eq 'user@慕田峪长城.网址'
    end
  end

  describe 'Callbacks' do
    describe 'Stripping content when required' do
      context 'with a remote account' do
        subject { Fabricate.build :account, domain: 'host.example', note: '   note   ', display_name: '   display name   ' }

        it 'preserves content' do
          expect { subject.valid? }
            .to not_change(subject, :note)
            .and not_change(subject, :display_name)
        end
      end

      context 'with a local account' do
        subject { Fabricate.build :account, domain: nil, note:, display_name: }

        context 'with populated fields' do
          let(:note) { '   note   ' }
          let(:display_name) { '   display name   ' }

          it 'strips content' do
            expect { subject.valid? }
              .to change(subject, :note).to('note')
              .and change(subject, :display_name).to('display name')
          end
        end

        context 'with empty fields' do
          let(:note) { nil }
          let(:display_name) { nil }

          it 'preserves content' do
            expect { subject.valid? }
              .to not_change(subject, :note)
              .and not_change(subject, :display_name)
          end
        end
      end
    end
  end

  describe 'AccountProfiles::Attribution.permits?' do
    subject { Fabricate(:account, attribution_domains: %w(example.com)) }

    it 'returns true for a matching domain' do
      expect(AccountProfiles::Attribution.permits?(subject.attribution_domains, 'example.com')).to be true
    end

    it 'returns true for a subdomain of a domain' do
      expect(AccountProfiles::Attribution.permits?(subject.attribution_domains, 'foo.example.com')).to be true
    end

    it 'requires a host label boundary' do
      expect(AccountProfiles::Attribution.permits?(subject.attribution_domains, 'notexample.com')).to be false
    end

    it 'returns false for a non-matching domain' do
      expect(AccountProfiles::Attribution.permits?(subject.attribution_domains, 'hoge.com')).to be false
    end
  end

  describe 'Normalizations' do
    describe 'username' do
      it { is_expected.to normalize(:username).from(" \u3000bob \t \u00a0 \n ").to('bob') }
    end

    describe 'attribution_domains' do
      it { is_expected.to normalize(:attribution_domains).from(['example.com', ' example.com ', ' example.net ']).to(['example.com', 'example.net']) }
      it { is_expected.to normalize(:attribution_domains).from(['https://example.com', 'http://example.net', '*.example.org']).to(['example.com', 'example.net', 'example.org']) }
      it { is_expected.to normalize(:attribution_domains).from(['', ' ', nil]).to([]) }
    end
  end

  describe 'Validations' do
    it { is_expected.to validate_presence_of(:username) }

    it { is_expected.to_not allow_value('').for(:domain) }

    context 'when account is local' do
      subject { Fabricate.build :account, domain: nil }

      let(:domains_limit) { described_class::ATTRIBUTION_DOMAINS_LIMIT }

      context 'with an existing differently-cased username account' do
        before { Fabricate :account, username: 'the_doctor' }

        it { is_expected.to_not allow_value('the_Doctor').for(:username) }
      end

      it { is_expected.to_not allow_value('support').for(:username) }

      it 'is valid when username is reserved but record has already been created' do
        account = Fabricate.build(:account, username: 'support')
        account.save(validate: false)
        expect(account.valid?).to be true
      end

      context 'with the instance actor' do
        subject { Fabricate.build :account, id: described_class::INSTANCE_ACTOR_ID, actor_type: 'Application', locked: true }

        it { is_expected.to allow_value('example.com').for(:username) }
      end

      it 'is valid if we are creating a possibly-conflicting instance actor account' do
        _account = Fabricate(:account, username: 'examplecom')
        instance_account = Fabricate.build(:account, id: described_class::INSTANCE_ACTOR_ID, actor_type: 'Application', locked: true, username: 'example.com')
        expect(instance_account.valid?).to be true
      end

      it { is_expected.to_not allow_values('the-doctor', 'the.doctor').for(:username) }

      it { is_expected.to validate_length_of(:username).is_at_most(described_class::USERNAME_LENGTH_LIMIT) }
      it { is_expected.to validate_length_of(:display_name).is_at_most(described_class::DISPLAY_NAME_LENGTH_LIMIT) }

      it { is_expected.to_not allow_values(account_note_over_limit).for(:note) }

      it { is_expected.to validate_absence_of(:inbox_url, :followers_url, :shared_inbox_url, :uri).on(:create) }

      it { is_expected.to allow_values([], ['example.com'], (1..domains_limit).to_a).for(:attribution_domains) }
      it { is_expected.to_not allow_values(['example com'], ['@'], (1..(domains_limit + 1)).to_a).for(:attribution_domains) }
    end

    context 'when account is remote' do
      subject { Fabricate.build :account, domain: 'host.example' }

      context 'when a normalized domain account exists' do
        subject { Fabricate.build :account, domain: 'xn--r9j5b5b' }

        before { Fabricate(:account, domain: 'にゃん', username: 'username') }

        it { is_expected.to_not allow_values('username', 'Username').for(:username) }
      end

      it { is_expected.to validate_length_of(:username).is_at_most(described_class::USERNAME_LENGTH_HARD_LIMIT) }

      it { is_expected.to allow_values('the-doctor', username_over_limit).for(:username) }
      it { is_expected.to_not allow_values('the doctor').for(:username) }

      it { is_expected.to allow_values(display_name_over_limit).for(:display_name) }

      it { is_expected.to allow_values(account_note_over_limit).for(:note) }
    end

    def username_over_limit
      'a' * described_class::USERNAME_LENGTH_LIMIT * 2
    end

    def display_name_over_limit
      'a' * described_class::DISPLAY_NAME_LENGTH_LIMIT * 2
    end

    def account_note_over_limit
      'a' * described_class::NOTE_LENGTH_LIMIT * 2
    end
  end

  describe 'account reads' do
    describe 'matches_uri_prefix' do
      let(:owner) { Fabricate(:account) }
      let!(:alice) { Fabricate :account, domain: 'host.example', uri: 'https://host.example/user/a' }
      let!(:bob) { Fabricate :account, domain: 'top-level.example', uri: 'https://top-level.example' }

      before do
        alice.follow!(owner)
        bob.follow!(owner)
      end

      def follower_uris(prefix)
        Account.read { |db| Relationships::Follows::Queries::FollowerUris.call(db, account_id: owner.id, prefix:) }
      end

      it 'returns accounts which start with the value' do
        results = follower_uris('https://host.example')

        expect(results.size)
          .to eq(1)
        expect(results)
          .to include(alice.uri)
          .and not_include(bob.uri)
      end

      it 'returns accounts which equal the value' do
        results = follower_uris('https://top-level.example')

        expect(results.size)
          .to eq(1)
        expect(results)
          .to include(bob.uri)
          .and not_include(alice.uri)
      end
    end

    describe 'auditable' do
      let!(:alice) { Fabricate :account }
      let!(:bob) { Fabricate :account }

      before do
        2.times { Fabricate :action_log, account: alice }
      end

      it 'returns distinct accounts with action log records' do
        results = described_class.auditable

        expect(results.size)
          .to eq(1)
        expect(results)
          .to include(alice)
          .and not_include(bob)
      end
    end

    describe 'matches_display_name' do
      it 'matches display name which starts with the given string' do
        match = Fabricate(:account, display_name: 'pattern and suffix')
        Fabricate(:account, display_name: 'prefix and pattern')

        expect(AccountFilter.new(display_name: 'pattern').page(1)).to eq [match]
      end
    end

    describe 'matches_username' do
      it 'matches display name which starts with the given string' do
        match = Fabricate(:account, username: 'pattern_and_suffix')
        Fabricate(:account, username: 'prefix_and_pattern')

        expect(AccountFilter.new(username: 'pattern').page(1)).to eq [match]
      end
    end

    describe 'by_domain_and_subdomains' do
      it 'returns exact domain matches' do
        account = Fabricate(:account, domain: 'example.com')
        expect(AccountMaintenance.domain_batches('example.com').flat_map(&:itself)).to eq [account]
      end

      it 'returns subdomains' do
        account = Fabricate(:account, domain: 'foo.example.com')
        expect(AccountMaintenance.domain_batches('example.com').flat_map(&:itself)).to eq [account]
      end

      it 'does not return partially matching domains' do
        account = Fabricate(:account, domain: 'grexample.com')
        expect(AccountMaintenance.domain_batches('example.com').flat_map(&:itself)).to_not eq [account]
      end
    end

    describe 'remote' do
      it 'returns an array of accounts who have a domain' do
        _account = Fabricate(:account, domain: nil)
        account_with_domain = Fabricate(:account, domain: 'example.com')
        expect(AccountMaintenance.remote_batches.flat_map(&:itself)).to contain_exactly(account_with_domain)
      end
    end

    describe 'local' do
      it 'returns an array of accounts who do not have a domain' do
        local_account = Fabricate(:account, domain: nil)
        _account_with_domain = Fabricate(:account, domain: 'example.com')
        expect(AccountFilter.new(origin: 'local').page(1)).to contain_exactly(local_account)
      end
    end

    describe 'partitioned' do
      it 'alternates domains in the cull queue before taking a second account from each' do
        matches = %w(a b a b)
        matches.size.times.to_a.shuffle.each do |index|
          matches[index] = Fabricate(:account, domain: matches[index], protocol: :activitypub)
        end

        ordered = AccountMaintenance.cull_batches(AccountMaintenance.cull_ids([]), []).flat_map(&:itself).force
        expect(ordered).to match_array(matches)
        expect(ordered.map(&:domain)).to eq(%w(a b a b))
      end
    end

    describe 'recent' do
      it 'returns accounts sorted by recent creation' do
        matches = Array.new(2) { Fabricate(:account) }
        expect(AccountFilter.new({}).page(1)).to eq(matches.reverse)
      end
    end

    describe 'searchable' do
      let!(:suspended_local)        { Fabricate(:account, suspended: true, username: 'suspended_local') }
      let!(:suspended_remote)       { Fabricate(:account, suspended: true, domain: 'example.org', username: 'suspended_remote') }
      let!(:silenced_local)         { Fabricate(:account, silenced: true, username: 'silenced_local') }
      let!(:silenced_remote)        { Fabricate(:account, silenced: true, domain: 'example.org', username: 'silenced_remote') }
      let!(:unconfirmed)            { Fabricate(:user, confirmed_at: nil).account }
      let!(:unapproved)             { Fabricate(:user, approved: false).account }
      let!(:unconfirmed_unapproved) { Fabricate(:user, confirmed_at: nil, approved: false).account }
      let!(:local_account)          { Fabricate(:account, username: 'local_account') }
      let!(:remote_account)         { Fabricate(:account, domain: 'example.org', username: 'remote_account') }

      before do
        # Accounts get automatically-approved depending on settings, so ensure they aren't approved
        unapproved.user.update(approved: false)
        unconfirmed_unapproved.user.update(approved: false)
      end

      it 'returns every usable non-suspended account' do
        expect(AccountMaintenance.searchable_batches(limit: 2).flat_map(&:itself)).to contain_exactly(silenced_local, silenced_remote, local_account, remote_account)
        expect(AccountMaintenance.searchable_batches(limit: 2).flat_map(&:itself)).to_not include(suspended_local, suspended_remote, unconfirmed, unapproved)
      end

      it 'keeps explicit exclusions in the searchable batch' do
        expect(AccountMaintenance.searchable_batches(except_id: remote_account.id).flat_map(&:itself)).to contain_exactly(silenced_local, silenced_remote, local_account)
      end
    end
  end

  context 'when is local' do
    it 'generates keys' do
      account = described_class.create!(domain: nil, username: 'user_without_keys')

      expect(account.public_key).to eq ''

      expect(account.keypair.keypair)
        .to be_private
        .and be_public
    end
  end

  context 'when is remote' do
    it 'does not generate keys' do
      key = OpenSSL::PKey::RSA.new(1024).public_key
      account = described_class.create!(domain: 'remote', uri: 'https://remote/actor', inbox_url: 'https://remote/actor/inbox', username: 'remote_user_with_public', public_key: key.to_pem)
      expect(account.keypair.keypair.params).to eq key.params
    end

    it 'normalizes domain' do
      account = described_class.create!(domain: 'にゃん', uri: 'https://xn--r9j5b5b/actor', inbox_url: 'https://xn--r9j5b5b/actor/inbox', username: 'remote_user_with_idn_domain')
      expect(account.domain).to eq 'xn--r9j5b5b'
    end
  end

  describe '#increment_count!' do
    subject { Fabricate(:account) }

    it 'increments the count in multi-threaded an environment when account_stat is not yet initialized' do
      subject

      multi_threaded_execution(15) do
        described_class.find(subject.id).increment_count!(:followers_count)
      end

      expect(subject.reload.followers_count).to eq 15
    end
  end

  describe '#featureable_by?' do
    subject { Fabricate.build(:account, domain: (local ? nil : 'example.com'), discoverable:, locked:, feature_approval_policy:) }

    let(:locked) { false }
    let(:local_account) { Fabricate(:account) }

    context 'when account is local' do
      let(:local) { true }
      let(:feature_approval_policy) { 0 }

      context 'when account is discoverable' do
        let(:discoverable) { true }

        context 'when the account is not locked' do
          let(:locked) { false }

          it 'returns `true`' do
            expect(subject.featureable_by?(local_account)).to be true
          end
        end

        context 'when the account is locked' do
          let(:locked) { true }

          it 'returns `false`' do
            expect(subject.featureable_by?(local_account)).to be false
          end

          context 'when the other account is a follower' do
            before do
              local_account.follow!(subject)
            end

            it 'returns `true`' do
              expect(subject.featureable_by?(local_account)).to be true
            end
          end
        end
      end

      context 'when account is not discoverable' do
        let(:discoverable) { false }

        it 'returns `false`' do
          expect(subject.featureable_by?(local_account)).to be false
        end
      end
    end

    context 'when account is remote' do
      let(:local) { false }
      let(:discoverable) { true }
      let(:feature_approval_policy) { (0b10 << 16) | 0 }

      context 'when the policy allows it' do
        it 'returns `true`' do
          expect(subject.featureable_by?(local_account)).to be true
        end
      end

      context 'when the policy forbids it' do
        let(:feature_approval_policy) { 0 }

        it 'returns `false`' do
          expect(subject.featureable_by?(local_account)).to be false
        end
      end
    end
  end

  describe 'AccountRefresh.background_refresh_due?' do
    subject { AccountRefresh.background_refresh_due?(account) }

    context 'when account is local' do
      let(:account) { Fabricate(:account) }

      it { is_expected.to be false }
    end

    context 'when account is remote' do
      let(:account) { Fabricate(:remote_account, last_webfingered_at:) }

      context 'when account has never been updated or last update is unknown' do
        let(:last_webfingered_at) { nil }

        it { is_expected.to be true }
      end

      context 'when account has not been updated for over a week' do
        let(:last_webfingered_at) { 8.days.ago }

        it { is_expected.to be true }
      end

      context 'when account has been updated in the last week' do
        let(:last_webfingered_at) { 4.days.ago }

        context 'when there is no other account from the same domain with an feature approval policy' do
          it { is_expected.to be false }
        end

        context 'when there is another account from the same domain with a feature approval policy' do
          before do
            Fabricate(:remote_account, domain: account.domain, feature_approval_policy: 1)
          end

          it { is_expected.to be true }
        end
      end
    end
  end

  describe 'AccountRefresh.schedule' do
    it 'queues an invalidated remote account even with a recent WebFinger check' do
      account = Fabricate(:remote_account, last_webfingered_at: Time.current, feature_approval_policy: 1)
      account.invalidate_username!

      AccountRefresh.schedule(account)

      expect(AccountRefreshWorker).to have_enqueued_sidekiq_job(account.id)
    end

    it 'does not queue a local account' do
      AccountRefresh.schedule(Fabricate(:account, last_webfingered_at: nil))

      expect(AccountRefreshWorker.jobs).to be_empty
    end
  end
end
