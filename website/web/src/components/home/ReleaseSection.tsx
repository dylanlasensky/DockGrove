import Image from "next/image";
import {formatPrice} from "@/lib/commerce";
import policy from "../../../public/product.json";
import Reveal from "./Reveal";
import s from "./Closing.module.scss";

export default function ReleaseSection() {
  return <section id="download" className={s.release} aria-labelledby="release-heading">
    <Reveal className={s.releasePanel}>
      <div>
        <Image src="/assets/DockGrove-icon.png" alt="" width={56} height={56} unoptimized/>
        <h2 id="release-heading">DockGrove for Mac</h2>
        <p>Public downloads and purchases are coming soon.</p>
        <a className={s.releaseLink} href="https://github.com/dylanlasensky/DockGrove/releases">View release updates <span aria-hidden="true">↗</span></a>
      </div>
      <dl className={s.releaseSpecs}>
        <div><dt>Planned price</dt><dd>{formatPrice(policy)} once</dd></div>
        <div><dt>License</dt><dd>Up to {policy.deviceLimit} personal Macs</dd></div>
        <div><dt>Compatibility</dt><dd>macOS 14 or later<br/><small>Apple silicon and Intel</small></dd></div>
      </dl>
    </Reveal>
  </section>;
}
