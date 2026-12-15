# frozen_string_literal: true

require 'rails_helper'

RSpec.describe 'Admin Rules' do
  describe 'editing translations' do
    let(:rule) { Fabricate(:rule) }

    before { sign_in Fabricate(:admin_user) }

    it 'renders saved translations and unfilled inputs for other known languages' do
      Fabricate(:rule_translation, rule:, language: 'en', text: 'Existing translation')
      Fabricate(:rule_translation, language: 'fr')

      get edit_admin_rule_path(rule)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include('Existing translation', 'rule[translations_attributes][1][language]')
      expect(rule.reload.translations.map(&:language)).to eq(['en'])
    end

    it 'updates and adds owned translations without touching a foreign ID' do
      own = Fabricate(:rule_translation, rule:, language: 'en')
      foreign = Fabricate(:rule_translation, language: 'fr')

      expect do
        patch admin_rule_path(rule), params: { rule: { translations_attributes: {
          '0' => { id: own.id, language: 'en', text: 'Updated text' },
          '1' => { language: 'es', text: 'New text' },
          '2' => { id: foreign.id, _destroy: '1' },
        } } }
      end.not_to change { foreign.reload.attributes }

      expect(response).to redirect_to(admin_rules_path)
      expect(rule.reload.translations.map(&:text)).to eq(['Updated text', 'New text'])
    end
  end

  describe 'POST /admin/rules' do
    before { sign_in Fabricate(:admin_user) }

    it 'gracefully handles invalid nested params' do
      post admin_rules_path(rule: 'invalid')

      expect(response)
        .to have_http_status(400)
    end
  end
end
