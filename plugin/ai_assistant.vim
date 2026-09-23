vim9script
#===============================================================================
#
# Vim plugin for AI Assistant (aico) integration.
#
# This plugin provides commands to interact with the aico CLI tool:
#   :AssistantModel    - Select an AI model interactively
#   :AssistantPersona  - Select a persona interactively
#   :AssistantSession  - Resume a saved session interactively
#   :Assistant [prompt] - Generate text using the current buffer as input
#   :AssistantApply [N] - Apply a proposed edit from the response buffer
#                         to its source buffer
#
# Maintainer:  Michito Maeda <michito.maeda@gmail.com>
# Last Change: 2025-12-06
#
#===============================================================================
import autoload '../autoload/ai_assistant.vim' as ai_assistant

command! -nargs=0 AssistantModel ai_assistant.ShowModelSelector()
command! -nargs=0 AssistantPersona ai_assistant.ShowPersonaSelector()
command! -nargs=0 AssistantSession ai_assistant.ShowSessionSelector()
command! -nargs=* -range Assistant ai_assistant.RunAssistant(<q-args>, <line1>, <line2>, <range>)
command! -nargs=? AssistantApply ai_assistant.ApplyProposal(<q-args>)
