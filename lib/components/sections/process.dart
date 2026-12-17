part of '../site_sections.dart';

extension _ProcessSection on AgencyPage {
  Component _process() => _el('section', [
    _el('div', [
      _el(
        'div',
        [
          _el(
            'div',
            [
              _referenceHeading('process'),
              _el(
                'div',
                [
                  _el(
                    'ol',
                    [
                      for (final _ in content.processSteps) _el('li', const [], classes: 'process-progress-step'),
                    ],
                    classes: 'process-progress',
                    attributes: {'aria-hidden': 'true'},
                  ),
                  _el(
                    'ol',
                    [
                      for (var i = 0; i < content.processSteps.length; i++)
                        _el('li', [
                          _el('div', [
                            _el('span', [
                              _text(_t(UiTextKey.stepLabel, values: {'number': '${i + 1}'.padLeft(2, '0')})),
                            ], classes: 'step-number'),
                            _el('div', [
                              _el('h3', [_text(content.processSteps[i].name)]),
                              _el('span', [_text(content.processSteps[i].duration)], classes: 'step-duration'),
                            ], classes: 'step-heading'),
                          ], classes: 'process-step-heading'),
                          _el('div', [
                            _el('p', [_text(content.processSteps[i].description)]),
                            _el('ul', [
                              for (final deliverable in content.processSteps[i].deliverables)
                                _el('li', [_text(deliverable)]),
                            ], classes: 'process-deliverables'),
                          ], classes: 'process-step-detail'),
                        ], classes: 'process-step'),
                    ],
                    id: 'processTrack',
                    classes: 'process-list',
                    attributes: {
                      'tabindex': '0',
                      'role': 'region',
                      'aria-label': _t(UiTextKey.processScrollerAria),
                      'aria-keyshortcuts': 'ArrowLeft ArrowRight Home End',
                    },
                  ),
                ],
                id: 'timelineEl',
                classes: 'process-timeline',
              ),
              _el('p', [_text(_t(UiTextKey.processScrollerHint))], classes: 'process-hint'),
            ],
            id: 'timelinePin',
            classes: 'process-pin',
          ),
        ],
        id: 'timelineStage',
        classes: 'process-stage',
      ),
    ], classes: 'wrap'),
  ], id: 'process');
}
