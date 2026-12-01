import {
  cargoCapacity,
  type Expedition,
  type Mineral,
  minerals,
  oxygenCapacity,
} from './Expedition';
import { SurveyMap } from './SurveyMap';
import './HuntHUD.css';

export class HuntHUD {
  private readonly root = document.createElement('section');
  readonly map: SurveyMap;
  readonly action: HTMLButtonElement;
  private readonly field: HTMLElement;
  private readonly station: HTMLElement;
  private readonly readout: HTMLElement;
  private readonly oxygen: HTMLMeterElement;
  private readonly oxygenTime: HTMLElement;
  private readonly mapButton: HTMLButtonElement;
  private readonly prompt: HTMLElement;
  private readonly title: HTMLElement;
  private readonly receiver: HTMLElement;
  private readonly receiverStatus: HTMLElement;
  private readonly bearingButton: HTMLButtonElement;
  private readonly cacheButton: HTMLButtonElement;
  private readonly note: HTMLElement;
  private readonly log: HTMLElement;
  private readonly assayButton: HTMLButtonElement;
  private readonly assayResult: HTMLElement;
  private readonly bottleButton: HTMLButtonElement;
  private readonly loss: HTMLElement;
  private readonly warning: HTMLElement;
  stationFocus: 'bench' | 'vault' | null = null;
  returnRequested = false;
  requested = false;
  bearingRequested = false;
  assayRequested = false;
  bottleRequested = false;
  cacheRequested = false;

  constructor(height: (x: number, z: number) => number, unlockAudio: () => void) {
    this.map = new SurveyMap(height);
    this.root.className = 'hunt-hud';
    this.root.setAttribute('aria-label', 'Lunar treasure hunt');
    this.root.innerHTML = `<div class="suit-warning" aria-hidden="true" hidden></div>
      <section class="hunt-loss" aria-labelledby="loss-title" hidden>
        <div><span class="hunt-title">Suit oxygen depleted</span>
        <h2 id="loss-title">You died</h2>
        <p>Your archived samples are safe. Loose samples remain at their dig sites.</p>
        <button class="hunt-return" type="button">Return to field station</button></div>
      </section>
      <section class="hunt-field">
      <button class="hunt-chart" type="button" aria-label="Enlarge survey map" aria-expanded="false" title="Resize map [M]"></button>
      <div class="hunt-panel"><div class="hunt-title hunt-field-title">Surface survey</div>
        <div class="hunt-air"><span>Suit O₂</span><b></b></div><meter aria-label="Oxygen remaining" min="0" max="${oxygenCapacity}" low="45" high="90" optimum="${oxygenCapacity}"></meter>
        <div class="hunt-cargo"></div><div class="hunt-guidance"></div>
        <button class="hunt-action" type="button"></button>
        <button class="hunt-cache" type="button" hidden></button>
        <div class="hunt-receiver" hidden>
          <p class="hunt-receiver-status" role="status"></p>
          <button class="hunt-bearing" type="button">Record bearing <kbd>F</kbd></button>
        </div>
      </div></section>
      <section class="hunt-station"><div class="hunt-station-header"><span class="hunt-title">Lunar survey</span><h2>Field station</h2></div>
        <p class="hunt-report" role="status"></p>
        <section class="hunt-log"><h3>Crew log</h3><p></p></section>
        <details class="hunt-bench" name="station-equipment"><summary>Geology bench</summary><p></p>
          <button class="hunt-assay" type="button">Assay volcanic glass</button></details>
        <details class="hunt-vault" name="station-equipment"><summary>Sample vault</summary><ul></ul></details>
        <div class="hunt-packing"><button class="hunt-bottle" type="button"></button>
          <button class="hunt-launch" type="button"><kbd>E</kbd> Depart in rover</button></div>
      </section>`;
    const el = <T extends HTMLElement>(s: string) => this.root.querySelector<T>(s) as T;
    this.loss = el('.hunt-loss');
    this.warning = el('.suit-warning');
    el('.hunt-return').onclick = () => {
      this.returnRequested = true;
    };
    this.field = el('.hunt-field');
    this.station = el('.hunt-station');
    const bench = el<HTMLDetailsElement>('.hunt-bench');
    const vault = el<HTMLDetailsElement>('.hunt-vault');
    bench.ontoggle = vault.ontoggle = () => {
      this.stationFocus = bench.open ? 'bench' : vault.open ? 'vault' : null;
    };
    this.readout = el('.hunt-cargo');
    this.oxygen = el('meter');
    this.oxygenTime = el('.hunt-air b');
    this.prompt = el('.hunt-guidance');
    this.title = el('.hunt-field-title');
    this.receiver = el('.hunt-receiver');
    this.receiverStatus = el('.hunt-receiver-status');
    this.bearingButton = el('.hunt-bearing');
    this.cacheButton = el('.hunt-cache');
    this.assayResult = el('.hunt-bench p');
    this.assayButton = el('.hunt-assay');
    this.bottleButton = el('.hunt-bottle');
    this.log = el('.hunt-log');
    this.note = el('.hunt-log p');
    this.action = el('.hunt-action');
    this.mapButton = el('.hunt-chart');
    this.mapButton.append(this.map.canvas);
    this.mapButton.onclick = () => this.toggleMap();
    this.bearingButton.onclick = () => {
      this.bearingRequested = true;
    };
    this.cacheButton.onclick = () => {
      this.cacheRequested = true;
    };
    this.assayButton.onclick = () => {
      this.assayRequested = true;
    };
    this.bottleButton.onclick = () => {
      this.bottleRequested = true;
    };
    this.action.onclick = el('.hunt-launch').onclick = () => {
      unlockAudio();
      this.requested = true;
    };
    document.body.append(this.root);
  }

  toggleMap() {
    const large = this.field.classList.toggle('expanded');
    this.map.expanded = large;
    this.mapButton.setAttribute('aria-expanded', String(large));
    this.mapButton.setAttribute('aria-label', large ? 'Reduce survey map' : 'Enlarge survey map');
  }

  showLoss() {
    this.warning.hidden = this.field.hidden = this.station.hidden = true;
    this.loss.hidden = false;
    this.loss.querySelector('button')?.focus({ preventScroll: true });
  }

  showBase(mission: Expedition) {
    this.loss.hidden = this.warning.hidden = true;
    this.map.draw(mission, mission.base, mission.base, 0);
    this.station.hidden = false;
    this.field.hidden = true;
    const report = this.station.querySelector('.hunt-report');
    if (report) report.textContent = mission.report;
    const { story } = mission;
    this.log.hidden = !story.visited;
    this.note.textContent =
      'From the shelter window, follow the notch between the twin spires. Look for orange soil at their feet.';
    this.bottleButton.hidden = !story.visited || story.cacheInstalled;
    this.bottleButton.textContent = mission.bottlePacked
      ? 'Unload oxygen bottle'
      : 'Pack oxygen bottle · 1 slot';
    this.bottleButton.setAttribute('aria-pressed', String(mission.bottlePacked));
    this.assayButton.hidden = !mission.glassArchived || story.assayed;
    const target = mission.assaySite;
    if (story.assayed && target) {
      const signal = mission.sites.indexOf(target) + 1;
      this.assayResult.textContent =
        target.location === 'base'
          ? `High-grade sample from signal ${signal} archived.`
          : `Signal ${signal} contains a rich deposit. The ring on the chart marks two specimens you can stow in one slot.`;
    } else if (story.assayed) {
      this.assayResult.textContent = 'The next survey will mark a rich deposit.';
    } else if (mission.glassArchived) {
      this.assayResult.textContent = 'A glass sample is ready for analysis.';
    } else {
      this.assayResult.textContent = 'Bring back an unusual soil sample for analysis.';
    }
    const rows = (Object.keys(minerals) as Mineral[])
      .filter((key) => key !== 'glass' || mission.collection.glass > 0)
      .map((key) => {
        const item = document.createElement('li');
        const gem = document.createElement('i');
        gem.style.color = minerals[key].color;
        const count = document.createElement('b');
        count.textContent = String(mission.collection[key]);
        item.append(gem, minerals[key].name, count);
        return item;
      });
    this.station.querySelector('ul')?.replaceChildren(...rows);
  }

  showField() {
    this.station.hidden = true;
    this.field.hidden = false;
  }

  update(
    mission: Expedition,
    guidance: string,
    action: string,
    receiverStatus = '',
    inside = false
  ) {
    const seconds = Math.ceil(mission.oxygen);
    this.field.classList.toggle('inside-shelter', inside);
    this.mapButton.hidden = inside;
    this.oxygen.value = seconds;
    this.oxygenTime.textContent = `${Math.floor(seconds / 60)}:${String(seconds % 60).padStart(2, '0')}`;
    const danger = Math.max(0, 1 - mission.oxygen / 45);
    this.warning.hidden = danger <= 0;
    this.warning.style.opacity = String(0.12 + danger * 0.8);
    this.warning.style.setProperty('--breath-period', seconds <= 15 ? '1.4s' : '2.8s');
    this.field.classList.toggle('low-air', danger > 0);
    this.title.textContent =
      danger > 0 ? 'Low oxygen' : inside ? 'Survey shelter' : 'Surface survey';
    const bottle = mission.bottlePacked ? ' · Oxygen bottle' : '';
    const hand = mission.hand ? ` · Carrying ${minerals[mission.hand.mineral].name}` : '';
    this.readout.textContent = `Rover cargo  ${mission.cargoUsed}/${cargoCapacity}${bottle}${hand}`;
    this.prompt.textContent = guidance;
    this.action.textContent = `${action} [E]`;
    this.action.hidden = !action;
    const receiverActive = mission.phase === 'drive' && !mission.story.visited && !inside;
    this.receiver.hidden = !receiverActive;
    this.bearingButton.hidden = mission.story.bearings.length >= 2;
    if (this.receiverStatus.textContent !== receiverStatus)
      this.receiverStatus.textContent = receiverStatus;
    this.cacheButton.hidden = !inside || (!mission.bottlePacked && !mission.story.cacheInstalled);
    this.cacheButton.textContent = mission.story.cacheInstalled
      ? 'Refill oxygen [G]'
      : 'Install oxygen cache [G]';
  }

  dispose() {
    this.root.remove();
  }
}
