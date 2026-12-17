# frozen_string_literal: true

require 'rails_helper'

RSpec.describe Admin::ActionLogFilter do
  describe described_class::ACTION_TYPE_MAP do
    subject { described_class }

    it 'matches the available dropdown labels' do
      expect(subject.keys)
        .to match_array(I18n.t('admin.action_logs.action_types', locale: :en).keys)
    end

    it 'has messages for each recorded action and target type' do
      subject.each_value do |type|
        key = "admin.action_logs.actions.#{type[:action]}_#{type[:target_type].underscore}_html"

        expect(I18n.exists?(key, :en)).to be(true), "Missing translation: #{key}"
      end
    end
  end

  describe '#page' do
    it 'pages only actions targeting the account or its user, not matching IDs of other types' do
      user = Fabricate(:user)
      older = Fabricate(:action_log, target: user.account, action: 'suspend')
      newer = Fabricate(:action_log, target: user, action: 'disable')
      Fabricate(:action_log, target_type: 'Report', target_id: user.account_id, action: 'resolve')
      Fabricate(:action_log, target: Fabricate(:account), action: 'suspend')
      allow(Kaminari.config).to receive(:default_per_page).and_return(1)

      filter = described_class.new(target_account_id: user.account_id)

      expect(filter.page(1)).to have_attributes(total_count: 2, to_a: [newer])
      expect(filter.page(2).to_a).to eq [older]
    end
  end

  describe '#recent' do
    it 'applies the target domain and type predicates before taking the newest entries' do
      older = Fabricate(:action_log, target_type: 'DomainBlock', human_identifier: 'blocked.example')
      newest = Fabricate(:action_log, target_type: 'DomainAllow', human_identifier: 'blocked.example')
      Fabricate(:action_log, target_type: 'Tag', human_identifier: 'blocked.example')
      Fabricate(:action_log, target_type: 'DomainBlock', human_identifier: 'unrelated.example')

      filter = described_class.new(target_domain: 'blocked.example')

      expect(filter.recent(limit: 1)).to eq [newest]
      expect(filter.recent(limit: 2)).to eq [newest, older]
    end
  end
end
