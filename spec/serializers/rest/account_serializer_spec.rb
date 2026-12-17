# frozen_string_literal: true

require 'rails_helper'

RSpec.describe REST::AccountSerializer do
  subject do
    serialized_record_json(account, described_class, options: {
      scope: current_user,
      scope_name: :current_user,
    })
  end

  let(:default_datetime) { DateTime.new(2024, 11, 28, 16, 20, 0) }
  let(:role)    { Fabricate(:user_role, name: 'Role', highlighted: true) }
  let(:user)    { Fabricate(:user, role: role) }
  let(:account) { user.account }
  let(:current_user) { Fabricate(:user) }

  context 'when the account is suspended' do
    before do
      AccountLifecycle::Availability.suspend!(account)
    end

    it 'returns empty roles' do
      expect(subject['roles']).to eq []
    end
  end

  context 'when the account has a highlighted role' do
    let(:role) { Fabricate(:user_role, name: 'Role', highlighted: true) }

    it 'returns the expected role' do
      expect(subject['roles'].first).to include({ 'name' => 'Role' })
    end
  end

  context 'when the account has a non-highlighted role' do
    let(:role) { Fabricate(:user_role, name: 'Role', highlighted: false) }

    it 'returns empty roles' do
      expect(subject['roles']).to eq []
    end
  end

  context 'when the account is memorialized' do
    before do
      account.memorialize!
    end

    it 'marks it as such' do
      expect(subject['memorial']).to be true
    end
  end

  context 'when created_at is populated' do
    before do
      account.account_stat.update!(created_at: default_datetime)
    end

    it 'parses as RFC 3339 datetime' do
      expect(subject)
        .to include(
          'created_at' => match_api_datetime_format
        )
    end
  end

  context 'when last_status_at is populated' do
    before do
      account.account_stat.update!(last_status_at: default_datetime)
    end

    it 'is serialized as yyyy-mm-dd' do
      expect(subject['last_status_at']).to eq('2024-11-28')
    end
  end

  describe '#feature_approval' do
    context 'when account is local' do
      context 'when account is discoverable' do
        it 'includes a policy that allows featuring' do
          expect(subject['feature_approval']).to include({
            'automatic' => ['public'],
            'manual' => [],
            'current_user' => 'automatic',
          })
        end

        context 'when account is locked' do
          let(:account) { Fabricate(:account, locked: true) }

          context 'when the current account does not follow the user' do
            it 'includes a policy that allows featuring for followers and has "denied" for the current user' do
              expect(subject['feature_approval']).to include({
                'automatic' => ['followers'],
                'manual' => [],
                'current_user' => 'denied',
              })
            end
          end

          context 'when the current account follows the user' do
            before { current_user.account.follow!(account) }

            it 'includes a policy that allows featuring for followers and has "automatic" for the current user' do
              expect(subject['feature_approval']).to include({
                'automatic' => ['followers'],
                'manual' => [],
                'current_user' => 'automatic',
              })
            end
          end
        end
      end

      context 'when account is not discoverable' do
        let(:account) { Fabricate(:account, discoverable: false) }

        it 'includes a policy that disallows featuring' do
          expect(subject['feature_approval']).to include({
            'automatic' => [],
            'manual' => [],
            'current_user' => 'denied',
          })
        end
      end
    end

    context 'when account is remote' do
      let(:account) { Fabricate(:account, domain: 'example.com', feature_approval_policy: 0b11000000000000000010) }

      it 'includes the matching policy' do
        expect(subject['feature_approval']).to include({
          'automatic' => ['followers', 'following'],
          'manual' => ['public'],
          'current_user' => 'manual',
        })
      end
    end
  end

  describe 'projected timeline authors' do
    def render(author, serializer = described_class)
      serialized_record_json(author, serializer, options: { scope: current_user, scope_name: :current_user,
                                                           home_status_page: true, home_render_reads: HomeStatusRenderReads::Page.new })
    end

    def projection(author)
      HomeTimelineDatabase.with { |db| TimelineAuthor.load(db, [author.id]).fetch(author.id) }
    end

    it 'matches the public and partial serializers without creating writable authors, users or counters' do
      user.update!(settings_attributes: { 'show_application' => false, 'noindex' => false })
      account.update!(locked: true, discoverable: true, fields: [{ name: 'Site', value: 'https://example.org' }])
      account.account_stat.update!(followers_count: -3, statuses_count: 13, last_status_at: default_datetime)
      current_user.account.follow!(account)
      full = render(account.reload)
      partial = render(account, REST::PartialAccountSerializer)
      [Account, User, AccountStat].each { |model| expect(model).not_to receive(:instantiate) }

      author = projection(account)

      expect(author).not_to respond_to(:save!, :private_key, :user_email)
      expect(author.user_shows_application?).to be(false)
      expect(render(author)).to eq(full)
      expect(render(author, REST::PartialAccountSerializer)).to eq(partial)
    end

    it 'respects directional viewer snapshots, including a negative entry installed after the page load' do
      account.update!(locked: true, discoverable: true)
      current_user.account.follow!(account)
      author = projection(account)
      expect(render(author).dig('feature_approval', 'current_user')).to eq('automatic')

      current_user.account.use_preloaded_relations!(following: {})
      expect(render(author).dig('feature_approval', 'current_user')).to eq('denied')
    end

    it 'matches remote handles, animated assets, unavailable redaction and an absent counter row' do
      remote = Fabricate(:account, domain: 'xn--bcher-kva.test', display_name: 'Remote Author')
      remote.account_stat.destroy! if remote.account_stat.persisted?
      remote.update_columns(avatar_file_name: 'a.v2.gif', avatar_content_type: 'image/gif', avatar_storage_schema_version: 1,
                            header_file_name: 'b.png', header_content_type: 'image/png', header_storage_schema_version: 0)
      expect(render(projection(remote))).to eq(render(remote.reload))
      remote.update_columns(suspended_at: Time.current, silenced_at: Time.current)
      expect(render(projection(remote))).to eq(render(remote.reload))
    end
  end
end
